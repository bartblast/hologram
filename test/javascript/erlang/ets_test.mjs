"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedFalse,
  assertBoxedTrue,
  assertPortOnceInTrace,
  buildArgumentErrorMsg,
  buildMultiArgumentErrorMsg,
  collectGarbage,
  defineRuntimeGlobals,
  nativeRecordFixture,
  raiseWithFrames,
} from "../support/helpers.mjs";

import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Binary from "../../../assets/js/erlang/binary.mjs";
import Erlang_Ets from "../../../assets/js/erlang/ets.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import EtsTable from "../../../assets/js/erts/ets_table.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/ets_test.exs
// Always update both together.

describe("Erlang_Ets", () => {
  const ets_all = Erlang_Ets["all/0"];
  const ets_delete_1 = Erlang_Ets["delete/1"];
  const ets_delete_2 = Erlang_Ets["delete/2"];
  const ets_delete_object = Erlang_Ets["delete_object/2"];
  const ets_first = Erlang_Ets["first/1"];
  const ets_first_lookup = Erlang_Ets["first_lookup/1"];
  const ets_give_away = Erlang_Ets["give_away/3"];
  const ets_info_1 = Erlang_Ets["info/1"];
  const ets_info_2 = Erlang_Ets["info/2"];
  const ets_insert = Erlang_Ets["insert/2"];
  const ets_insert_new = Erlang_Ets["insert_new/2"];
  const ets_internal_delete_all = Erlang_Ets["internal_delete_all/2"];
  const ets_internal_select_delete = Erlang_Ets["internal_select_delete/2"];
  const ets_is_compiled_ms = Erlang_Ets["is_compiled_ms/1"];
  const ets_last = Erlang_Ets["last/1"];
  const ets_last_lookup = Erlang_Ets["last_lookup/1"];
  const ets_lookup = Erlang_Ets["lookup/2"];
  const ets_lookup_element_3 = Erlang_Ets["lookup_element/3"];
  const ets_lookup_element_4 = Erlang_Ets["lookup_element/4"];
  const ets_match = Erlang_Ets["match/2"];
  const ets_match_1 = Erlang_Ets["match/1"];
  const ets_match_3 = Erlang_Ets["match/3"];
  const ets_match_object = Erlang_Ets["match_object/2"];
  const ets_match_object_1 = Erlang_Ets["match_object/1"];
  const ets_match_object_3 = Erlang_Ets["match_object/3"];
  const ets_match_spec_compile = Erlang_Ets["match_spec_compile/1"];
  const ets_match_spec_run_r = Erlang_Ets["match_spec_run_r/3"];
  const ets_member = Erlang_Ets["member/2"];
  const ets_new = Erlang_Ets["new/2"];
  const ets_next = Erlang_Ets["next/2"];
  const ets_rename = Erlang_Ets["rename/2"];
  const ets_safe_fixtable = Erlang_Ets["safe_fixtable/2"];
  const ets_select = Erlang_Ets["select/2"];
  const ets_select_1 = Erlang_Ets["select/1"];
  const ets_select_3 = Erlang_Ets["select/3"];
  const ets_select_count = Erlang_Ets["select_count/2"];
  const ets_select_replace = Erlang_Ets["select_replace/2"];
  const ets_select_reverse = Erlang_Ets["select_reverse/2"];
  const ets_select_reverse_1 = Erlang_Ets["select_reverse/1"];
  const ets_select_reverse_3 = Erlang_Ets["select_reverse/3"];
  const ets_setopts = Erlang_Ets["setopts/2"];
  const ets_slot = Erlang_Ets["slot/2"];
  const ets_take = Erlang_Ets["take/2"];
  const ets_whereis = Erlang_Ets["whereis/1"];

  const TABLE_TYPES = ["bag", "duplicate_bag", "ordered_set", "set"];

  const atom = Type.atom;
  const float = Type.float;
  const integer = Type.integer;
  const tuple = Type.tuple;

  const a = atom("a");
  const b = atom("b");
  const endOfTable = atom("$end_of_table");
  const isFalse = Type.boolean(false);
  const isTrue = Type.boolean(true);
  const namedTable = atom("named_table");
  const newName = atom("hologram_ets_test_renamed");
  const tableName = atom("hologram_ets_test");

  function newTable(options = []) {
    return ets_new(tableName, Type.list(options));
  }

  // A table of the given type with the objects.
  function newTableWith(type, stored, options = []) {
    const table = newTable([atom(type), ...options]);
    ets_insert(table, Type.list(stored));

    return table;
  }

  // The write_concurrency option with a fixed number of locks.
  function fixedLocks(count) {
    return tuple([
      atom("write_concurrency"),
      tuple([atom("debug_hash_fixed_number_of_locks"), count]),
    ]);
  }

  // Checks a batch and the continuation after it, given as an array with null for its compiled
  // match spec.
  function assertBatch(result, batch, continuation) {
    const [givenBatch, givenContinuation] = result;
    const specIndex = continuation.indexOf(null);

    assertBoxedTrue(ets_is_compiled_ms(givenContinuation[specIndex]));
    assert.deepStrictEqual(givenBatch, Type.list(batch));

    assert.deepStrictEqual(
      givenContinuation.with(specIndex, null),
      continuation,
    );
  }

  // Checks what's in the table, in any order.
  function assertLeft(table, expected) {
    const spec = Type.list([
      tuple([atom("_"), Type.list(), Type.list([atom("$_")])]),
    ]);
    const left = Type.listToArray(ets_select(table, spec));

    assert.sameDeepMembers(left, expected);

    assert.deepStrictEqual(
      ets_info_2(table, atom("size")),
      integer(expected.length),
    );
  }

  // A match spec that gives the whole object for each of the heads.
  function specFor(heads) {
    return Type.list(
      heads.map((head) => tuple([head, Type.list(), Type.list([atom("$_")])])),
    );
  }

  // Runs the function in a new process, which stays alive, and returns {process, result}.
  function runInProcess(fun) {
    let result;

    const process = Scheduler.spawn(() => {
      result = fun();
      return Scheduler.pause(null);
    }, []);

    Scheduler.run();
    assert.strictEqual(process.status, "waiting");

    return {process, result};
  }

  // An option that's a pair, given the texts of its atoms.
  function pair(key, value) {
    return tuple([atom(key), atom(value)]);
  }

  // Makes a table with the given options and returns its settings.
  function settingsOf(options) {
    return ERTS.etsTables.find(newTable(options), "read");
  }

  beforeEach(() => {
    ERTS.etsTables.reset();
    Scheduler.reset();
    ERTS.scheduler = Scheduler;
  });

  afterEach(() => {
    ERTS.etsTables.reset();
    Scheduler.reset();
    ERTS.scheduler = null;
  });

  // The Elixir tests look only at their own tables, since the VM has others.
  describe("all/0", () => {
    // Client-only: the BEAM always has tables of its own.
    it("no tables", () => {
      assert.deepStrictEqual(ets_all(), Type.list());
    });

    it("has the name of a named table and the reference of an unnamed one", () => {
      const unnamedTable = newTable();
      newTable([namedTable]);

      assert.deepStrictEqual(ets_all(), Type.list([unnamedTable, tableName]));
    });

    it("has the private tables of other processes", () => {
      const {result: table} = runInProcess(() => newTable([atom("private")]));

      assert.deepStrictEqual(ets_all(), Type.list([table]));
    });

    it("doesn't have a deleted table", () => {
      const table1 = newTable();
      const table2 = newTable();
      ets_delete_1(table1);

      assert.deepStrictEqual(ets_all(), Type.list([table2]));
    });

    it("has the new name of a renamed table", () => {
      newTable([namedTable]);
      ets_rename(tableName, newName);

      assert.deepStrictEqual(ets_all(), Type.list([newName]));
    });
  });

  describe("delete/1", () => {
    it("unnamed table", () => {
      const table = newTable();

      assertBoxedTrue(ets_delete_1(table));
      assert.strictEqual(ERTS.etsTables.find(table, "read"), "id");
    });

    it("named table, whose name is free again", () => {
      newTable([namedTable]);

      assertBoxedTrue(ets_delete_1(tableName));
      assert.strictEqual(newTable([namedTable]), tableName);
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));

      assertBoxedTrue(ets_delete_1(table));
      assert.strictEqual(ERTS.etsTables.find(table, "read"), "id");
    });

    it("raises ArgumentError if the table of another process isn't public", () => {
      for (const protection of ["protected", "private"]) {
        const {result: table} = runInProcess(() =>
          newTable([atom(protection)]),
        );

        assertBoxedError(
          () => ets_delete_1(table),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier refers to an ETS table with insufficient access rights",
          ),
        );
      }
    });

    it("raises ArgumentError if there's no table with the name", () => {
      // An unnamed table doesn't take its name.
      newTable();

      assertBoxedError(
        () => ets_delete_1(tableName),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the table was already deleted", () => {
      const table = newTable();
      ets_delete_1(table);

      assertBoxedError(
        () => ets_delete_1(table),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the reference isn't a table's", () => {
      assertBoxedError(
        () => ets_delete_1(ERTS.uniqueReference()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid table identifier"),
      );
    });

    it("raises ArgumentError if the argument is neither an atom nor a reference", () => {
      assertBoxedError(
        () => ets_delete_1(integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom or a table identifier"),
      );
    });
  });

  describe("delete/2", () => {
    it("deletes all objects with the key and no others", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object1 = tuple([a, integer(1)]);
        const object2 = tuple([a, integer(2)]);
        const object3 = tuple([b, integer(1)]);
        ets_insert(table, Type.list([object1, object2, object3]));

        assertBoxedTrue(ets_delete_2(table, a));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list());
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([object3]));
      }
    });

    it("missing key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assertBoxedTrue(ets_delete_2(table, a));

        ets_insert(table, tuple([b]));
        assertBoxedTrue(ets_delete_2(table, a));
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([tuple([b])]));
      }
    });

    it("keys that are equal but not strictly equal", () => {
      const object1 = tuple([integer(1), a]);
      const object2 = tuple([float(1.0), b]);

      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([object1, object2]));

        assertBoxedTrue(ets_delete_2(table, integer(1)));
        assert.deepStrictEqual(ets_lookup(table, integer(1)), Type.list());

        assert.deepStrictEqual(
          ets_lookup(table, float(1.0)),
          Type.list([object2]),
        );
      }

      const table = newTable([atom("ordered_set")]);
      ets_insert(table, tuple([float(1.0), a]));

      assertBoxedTrue(ets_delete_2(table, integer(1)));
      assert.deepStrictEqual(ets_lookup(table, float(1.0)), Type.list());
    });

    it("an object inserted again after its key was deleted", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object = tuple([a, integer(2)]);
        ets_insert(table, tuple([a, integer(1)]));
        ets_delete_2(table, a);

        assertBoxedTrue(ets_insert(table, object));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
      }
    });

    it("doesn't change a list returned earlier", () => {
      const table = newTable([atom("duplicate_bag")]);
      const objects = [tuple([a, integer(1)]), tuple([a, integer(2)])];
      ets_insert(table, Type.list(objects));

      const result = ets_lookup(table, a);
      ets_delete_2(table, a);

      assert.deepStrictEqual(result, Type.list(objects));
    });

    it("named table", () => {
      newTable([namedTable]);
      ets_insert(tableName, tuple([a]));

      assertBoxedTrue(ets_delete_2(tableName, a));
      assert.deepStrictEqual(ets_lookup(tableName, a), Type.list());
    });

    it("keypos other than 1", () => {
      const table = newTable([tuple([atom("keypos"), integer(2)])]);
      const object = tuple([a, b]);
      ets_insert(table, object);

      assertBoxedTrue(ets_delete_2(table, a));
      assert.deepStrictEqual(ets_lookup(table, b), Type.list([object]));

      assertBoxedTrue(ets_delete_2(table, b));
      assert.deepStrictEqual(ets_lookup(table, b), Type.list());
    });

    it("keypos cut to a number below 1", () => {
      for (const type of TABLE_TYPES) {
        for (const keypos of [4294967295, 4294967296, 2147483648]) {
          const table = newTable([
            atom(type),
            tuple([atom("keypos"), integer(keypos)]),
          ]);

          assertBoxedTrue(ets_delete_2(table, a));
        }
      }
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => {
        const newTableId = newTable([atom("public")]);
        ets_insert(newTableId, tuple([a]));

        return newTableId;
      });

      assertBoxedTrue(ets_delete_2(table, a));
      assert.deepStrictEqual(ets_lookup(table, a), Type.list());
    });

    it("raises ArgumentError if the table of another process isn't public", () => {
      for (const protection of ["protected", "private"]) {
        const {result: table} = runInProcess(() =>
          newTable([atom(protection)]),
        );

        assertBoxedError(
          () => ets_delete_2(table, a),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier refers to an ETS table with insufficient access rights",
          ),
        );
      }
    });

    it("raises ArgumentError if there's no table with the name", () => {
      assertBoxedError(
        () => ets_delete_2(tableName, a),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the table was deleted", () => {
      const table = newTable();
      ets_delete_1(table);

      assertBoxedError(
        () => ets_delete_2(table, a),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the reference isn't a table's", () => {
      assertBoxedError(
        () => ets_delete_2(ERTS.uniqueReference(), a),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid table identifier"),
      );
    });

    it("raises ArgumentError if the first argument is neither an atom nor a reference", () => {
      assertBoxedError(
        () => ets_delete_2(integer(1), a),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom or a table identifier"),
      );
    });
  });

  describe("delete_object/2", () => {
    it("deletes the object and no others", () => {
      const [object1, object2, object3] = [1, 2, 3].map((value) =>
        tuple([a, integer(value)]),
      );
      const other = tuple([b, integer(1)]);

      for (const [type, expected] of [
        ["bag", [object1, object3]],
        ["duplicate_bag", [object1, object3]],
        ["ordered_set", []],
        ["set", []],
      ]) {
        const table = newTable([atom(type)]);
        ets_insert(
          table,
          Type.list([other, object2, object1, object2, object3, object2]),
        );

        // The bag keeps the first copy's place, so object1 comes first once object2 is gone.
        assertBoxedTrue(ets_delete_object(table, object2));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list(expected));
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([other]));
      }
    });

    it("an object that isn't strictly equal to a stored one deletes nothing", () => {
      const object = tuple([integer(1), integer(2)]);

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assertBoxedTrue(ets_delete_object(table, object));

        ets_insert(table, object);

        for (const other of [
          tuple([integer(1), a]),
          tuple([integer(1), float(2.0)]),
          tuple([float(1.0), integer(2)]),
          tuple([integer(1)]),
          tuple([a, integer(2)]),
        ]) {
          assertBoxedTrue(ets_delete_object(table, other));
          assert.deepStrictEqual(
            ets_lookup(table, integer(1)),
            Type.list([object]),
          );
        }
      }
    });

    it("an object inserted again comes last", () => {
      const object1 = tuple([a, integer(1)]);
      const object2 = tuple([a, integer(2)]);

      for (const type of ["bag", "duplicate_bag"]) {
        for (const isFixed of [false, true]) {
          const table = newTable([atom(type)]);
          ets_safe_fixtable(table, Type.boolean(isFixed));
          ets_insert(table, Type.list([object1, object2]));
          ets_delete_object(table, object1);
          ets_insert(table, object1);

          assert.deepStrictEqual(
            ets_lookup(table, a),
            Type.list([object2, object1]),
          );
        }
      }
    });

    it("a walk of a fixed table goes on from a key whose last object was deleted", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([tuple([a]), tuple([b])]));
        ets_safe_fixtable(table, Type.boolean(true));

        const key1 = ets_first(table);
        const key2 = ets_next(table, key1);

        assertBoxedTrue(ets_delete_object(table, tuple([key1])));
        assertBoxedFalse(ets_member(table, key1));
        assert.deepStrictEqual(ets_next(table, key1), key2);
      }
    });

    it("keypos other than 1", () => {
      const table = newTable([tuple([atom("keypos"), integer(2)])]);
      ets_insert(table, tuple([a, b]));

      assertBoxedTrue(ets_delete_object(table, tuple([b, b])));
      assertBoxedTrue(ets_member(table, b));

      assertBoxedTrue(ets_delete_object(table, tuple([a, b])));
      assertBoxedFalse(ets_member(table, b));
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));
      ets_insert(table, tuple([a]));

      assertBoxedTrue(ets_delete_object(table, tuple([a])));
      assertBoxedFalse(ets_member(table, a));
    });

    it("raises ArgumentError if the second argument can't be an object of the table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);

        for (const [object, message] of [
          [tuple([a]), "argument error"],
          [tuple([]), buildArgumentErrorMsg(2, "is an empty tuple")],
          [a, buildArgumentErrorMsg(2, "not a tuple")],
          [Type.list([tuple([a, b])]), buildArgumentErrorMsg(2, "not a tuple")],
        ]) {
          assertBoxedError(
            () => ets_delete_object(table, object),
            "ArgumentError",
            message,
          );
        }
      }
    });

    it("raises ArgumentError if the table can't be written", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private", "protected"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_delete_object(table, tuple([a])),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );

        assertBoxedError(
          () => ets_delete_object(table, a),
          "ArgumentError",
          buildMultiArgumentErrorMsg([
            [1, message],
            [2, "not a tuple"],
          ]),
        );
      }
    });
  });

  describe("first/1", () => {
    it("empty table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(ets_first(table), endOfTable);

        ets_insert(table, tuple([a]));
        ets_delete_2(table, a);
        assert.deepStrictEqual(ets_first(table), endOfTable);
      }
    });

    it("one key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, tuple([a, b]));

        assert.deepStrictEqual(ets_first(table), b);
      }
    });

    it("several objects with the key", () => {
      const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list(objects));

        assert.deepStrictEqual(ets_first(table), a);
      }
    });

    it("several keys in an ordered set", () => {
      const table = newTable([atom("ordered_set")]);
      const keys = [b, integer(2), Type.bitstring("c"), float(1.0), a];
      ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      assert.deepStrictEqual(ets_first(table), float(1.0));
    });

    it("several keys in a table that isn't an ordered set", () => {
      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        const objects = [tuple([a]), tuple([b]), tuple([integer(1)])];
        ets_insert(table, Type.list(objects));

        const result = ets_first(table);

        assert.isTrue(
          objects.some((object) =>
            Interpreter.isStrictlyEqual(result, Type.tupleGet(object, 0)),
          ),
        );
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        assert.deepStrictEqual(ets_first(table), a);
      }
    });

    it("raises ArgumentError if the table of another process is private", () => {
      const {result: table} = runInProcess(() => newTable([atom("private")]));

      assertBoxedError(
        () => ets_first(table),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights",
        ),
      );
    });

    it("raises ArgumentError if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const [table, message] of [
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_first(table),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("first_lookup/1", () => {
    it("empty table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(ets_first_lookup(table), endOfTable);

        ets_insert(table, tuple([a]));
        ets_delete_2(table, a);
        assert.deepStrictEqual(ets_first_lookup(table), endOfTable);
      }
    });

    it("one key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, tuple([a, b]));

        assert.deepStrictEqual(
          ets_first_lookup(table),
          tuple([b, Type.list([tuple([a, b])])]),
        );
      }
    });

    it("several objects with the key", () => {
      const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list(objects));

        assert.deepStrictEqual(
          ets_first_lookup(table),
          tuple([a, Type.list(objects)]),
        );
      }
    });

    it("several keys in an ordered set", () => {
      const table = newTable([atom("ordered_set")]);
      const keys = [b, integer(2), Type.bitstring("c"), float(1.0), a];
      ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      assert.deepStrictEqual(
        ets_first_lookup(table),
        tuple([float(1.0), Type.list([tuple([float(1.0)])])]),
      );
    });

    it("several keys in a table that isn't an ordered set", () => {
      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        const objects = [tuple([a]), tuple([b]), tuple([integer(1)])];
        ets_insert(table, Type.list(objects));

        const result = ets_first_lookup(table);

        assert.isTrue(
          objects.some((object) =>
            Interpreter.isStrictlyEqual(
              result,
              tuple([Type.tupleGet(object, 0), Type.list([object])]),
            ),
          ),
        );
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        assert.deepStrictEqual(
          ets_first_lookup(table),
          tuple([a, Type.list([tuple([a])])]),
        );
      }
    });

    it("raises ArgumentError if the table of another process is private", () => {
      const {result: table} = runInProcess(() => newTable([atom("private")]));

      assertBoxedError(
        () => ets_first_lookup(table),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights",
        ),
      );
    });

    it("raises ArgumentError if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const [table, message] of [
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_first_lookup(table),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("give_away/3", () => {
    const gift = tuple([integer(1)]);

    function assertRaises(table, pid, ...messages) {
      assertBoxedError(
        () => ets_give_away(table, pid, gift),
        "ArgumentError",
        buildMultiArgumentErrorMsg(messages),
      );
    }

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      return process.pid;
    }

    // Ends a process of runInProcess().
    function end(process) {
      process.next = () => Scheduler.state.stack.pop();
      Scheduler.resume(process);
      Scheduler.run();
      assert.strictEqual(process.status, "done");
    }

    function info(table, item) {
      return ets_info_2(table, atom(item));
    }

    function messages(process) {
      return process.mailbox.toArray();
    }

    function transferMessage(table, fromPid) {
      return tuple([atom("ETS-TRANSFER"), table, fromPid, gift]);
    }

    it("unnamed table", () => {
      const {process} = runInProcess(() => null);
      const table = newTable();

      assertBoxedTrue(ets_give_away(table, process.pid, gift));

      assert.deepStrictEqual(info(table, "owner"), process.pid);
      assert.deepStrictEqual(messages(process), [
        transferMessage(table, ERTS.INIT_PID),
      ]);
    });

    it("named table, also when it's given by its reference", () => {
      for (const getId of [() => tableName, () => ets_whereis(tableName)]) {
        const {process} = runInProcess(() => null);
        newTable([namedTable]);

        assertBoxedTrue(ets_give_away(getId(), process.pid, gift));

        assert.deepStrictEqual(info(tableName, "owner"), process.pid);
        assert.deepStrictEqual(messages(process), [
          transferMessage(tableName, ERTS.INIT_PID),
        ]);

        end(process);
      }
    });

    it("the new owner gets the access, and the old one keeps what the protection gives", () => {
      const object = tuple([a]);
      const table = newTable();
      ets_insert(table, object);

      const {process} = runInProcess(() => null);
      ets_give_away(table, process.pid, gift);

      assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));

      assertBoxedError(
        () => ets_insert(table, object),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights",
        ),
      );

      let result;

      process.next = () => {
        result = ets_insert(table, tuple([b]));
        return Scheduler.pause(null);
      };

      Scheduler.resume(process);
      Scheduler.run();

      assertBoxedTrue(result);
      assert.deepStrictEqual(info(table, "size"), integer(2));
    });

    it("the table goes when its new owner ends", () => {
      const {process} = runInProcess(() => null);
      const table = newTable();
      ets_give_away(table, process.pid, gift);
      end(process);

      assert.deepStrictEqual(info(table, "owner"), atom("undefined"));
    });

    it("the table stays when its old owner ends", () => {
      const {process, result: table} = runInProcess(() => {
        const table = newTable();
        ets_give_away(table, ERTS.INIT_PID, gift);

        return table;
      });

      end(process);

      assert.deepStrictEqual(info(table, "owner"), ERTS.INIT_PID);
      assertBoxedTrue(ets_insert(table, tuple([a])));
      assert.deepStrictEqual(messages(Scheduler.lookup(ERTS.INIT_PID)), [
        transferMessage(table, process.pid),
      ]);
    });

    it("keeps the heir and the fixations", () => {
      const {process} = runInProcess(() => null);
      const table = newTable([tuple([atom("heir"), ERTS.INIT_PID, a])]);
      ets_safe_fixtable(table, isTrue);
      ets_give_away(table, process.pid, gift);

      assert.deepStrictEqual(info(table, "heir"), ERTS.INIT_PID);

      assert.deepStrictEqual(
        Type.tupleGet(info(table, "safe_fixed"), 1),
        Type.list([tuple([ERTS.INIT_PID, integer(1)])]),
      );
    });

    it("the heir gets the table from the new owner when that one ends", () => {
      const {process} = runInProcess(() => null);
      const table = newTable([tuple([atom("heir"), ERTS.INIT_PID, gift])]);
      ets_give_away(table, process.pid, a);
      end(process);

      assert.deepStrictEqual(info(table, "owner"), ERTS.INIT_PID);
      assert.deepStrictEqual(messages(Scheduler.lookup(ERTS.INIT_PID)), [
        transferMessage(table, process.pid),
      ]);
    });

    // The Elixir test decodes the PID to get a copy.
    it("a copy of the new owner's PID", () => {
      const {process} = runInProcess(() => null);
      const {node, segments} = process.pid;
      const table = newTable();

      ets_give_away(table, Type.pid(node, segments.slice()), gift);

      assert.strictEqual(ERTS.etsTables.find(table, "info").owner, process.pid);

      end(process);
      assert.deepStrictEqual(info(table, "owner"), atom("undefined"));
    });

    // Client-only: on the BEAM the device is the test VM's own.
    it("a standard output device as the new owner or the heir", () => {
      const devicePid = ERTS.standardDevices.userPid;
      const table1 = newTable();

      assertBoxedTrue(ets_give_away(table1, devicePid, gift));
      assert.deepStrictEqual(info(table1, "owner"), devicePid);

      const {process, result: table2} = runInProcess(() =>
        newTable([tuple([atom("heir"), devicePid, gift])]),
      );

      end(process);

      assert.deepStrictEqual(info(table2, "owner"), devicePid);
      assert.deepStrictEqual(messages(Scheduler.lookup(devicePid)), []);
    });

    it("raises ArgumentError if the process isn't alive", () => {
      const table = newTable();

      for (const pid of [deadPid(), Type.pid("x", [1, 0, 1])]) {
        assertRaises(table, pid, [2, "the pid refers to a terminated process"]);
      }

      assert.deepStrictEqual(info(table, "owner"), ERTS.INIT_PID);
    });

    it("raises ArgumentError if the 2nd argument isn't a PID", () => {
      const table = newTable();

      for (const term of [a, integer(1), ERTS.uniqueReference()]) {
        assertRaises(table, term, [2, "not a pid"]);
      }
    });

    it("raises ArgumentError if the current process already owns the table", () => {
      const table = newTable();

      assertRaises(table, ERTS.INIT_PID, [
        2,
        "the process is already the owner of the table",
      ]);
    });

    it("raises ArgumentError if the public table is another process's", () => {
      const {process, result: table} = runInProcess(() =>
        newTable([atom("public")]),
      );

      // To itself and to the owner
      for (const pid of [ERTS.INIT_PID, process.pid]) {
        assertRaises(table, pid, [2, "the current process is not the owner"]);
      }

      // The 2nd argument is checked first.
      assertRaises(table, deadPid(), [
        2,
        "the pid refers to a terminated process",
      ]);
      assertRaises(table, a, [2, "not a pid"]);

      assert.deepStrictEqual(info(table, "owner"), process.pid);
    });

    it("raises ArgumentError if the table can't be written to", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      const {result: protectedTable} = runInProcess(() => newTable());

      const accessMessage =
        "the table identifier refers to an ETS table with insufficient access rights";

      const idMessage =
        "the table identifier does not refer to an existing ETS table";

      for (const [table, message] of [
        [privateTable, accessMessage],
        [protectedTable, accessMessage],
        [tableName, idMessage],
        [deletedTable, idMessage],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        // A process that isn't alive is left out, a term that isn't a PID is reported too.
        assertRaises(table, ERTS.INIT_PID, [1, message]);
        assertRaises(table, deadPid(), [1, message]);
        assertRaises(table, a, [1, message], [2, "not a pid"]);
      }
    });

    // Client-only: the BEAM always has a scheduler.
    it("always raises in a build without the scheduler", () => {
      const {process} = runInProcess(() => null);
      ERTS.scheduler = null;
      const table = newTable();

      assertRaises(table, process.pid, [
        2,
        "the pid refers to a terminated process",
      ]);

      assertRaises(table, ERTS.INIT_PID, [
        2,
        "the process is already the owner of the table",
      ]);
    });
  });

  describe("info/1", () => {
    it("has the items in the BEAM's order", () => {
      const {process} = runInProcess(() => null);

      const table = newTable([
        atom("bag"),
        atom("public"),
        atom("compressed"),
        tuple([atom("keypos"), integer(2)]),
        tuple([atom("heir"), process.pid, integer(1)]),
        pair("read_concurrency", "true"),
        pair("write_concurrency", "auto"),
      ]);

      ets_insert(table, tuple([a, b]));

      assert.deepStrictEqual(
        ets_info_1(table),
        Type.keywordList([
          [atom("id"), table],
          [atom("decentralized_counters"), isTrue],
          [atom("read_concurrency"), isTrue],
          [atom("write_concurrency"), atom("auto")],
          [atom("compressed"), isTrue],
          [atom("memory"), ets_info_2(table, atom("memory"))],
          [atom("owner"), ERTS.INIT_PID],
          [atom("heir"), process.pid],
          [atom("name"), tableName],
          [atom("size"), integer(1)],
          [atom("node"), atom("hologram_client")],
          [atom("named_table"), isFalse],
          [atom("type"), atom("bag")],
          [atom("keypos"), integer(2)],
          [atom("protection"), atom("public")],
        ]),
      );
    });

    it("has the values info/2 gives, for each table type", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([tuple([a]), tuple([b])]));

        const items = Type.listToArray(ets_info_1(table));
        assert.strictEqual(items.length, 15);

        for (const item of items) {
          assert.deepStrictEqual(
            Type.tupleGet(item, 1),
            ets_info_2(table, Type.tupleGet(item, 0)),
          );
        }
      }
    });

    it("a named table, by its name and by its reference", () => {
      newTable([namedTable]);
      const reference = ets_whereis(tableName);
      const result = ets_info_1(tableName);

      assert.deepStrictEqual(ets_info_1(reference), result);
      assert.deepStrictEqual(
        Type.listHead(result),
        tuple([atom("id"), reference]),
      );
    });

    it("a private table of another process", () => {
      const {process, result: table} = runInProcess(() =>
        newTable([atom("private")]),
      );

      const items = Type.listToArray(ets_info_1(table));

      assert.deepStrictEqual(items[6], tuple([atom("owner"), process.pid]));
      assert.deepStrictEqual(
        items[14],
        tuple([atom("protection"), atom("private")]),
      );
    });

    it("returns :undefined if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const table of [tableName, deletedTable]) {
        assert.deepStrictEqual(ets_info_1(table), atom("undefined"));
      }
    });

    it("raises ArgumentError if the argument can't be a table", () => {
      for (const [table, message] of [
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_info_1(table),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("info/2", () => {
    // The value of the item, given its name.
    function info(table, itemName) {
      return ets_info_2(table, atom(itemName));
    }

    function endProcess(process) {
      process.next = () => Scheduler.state.stack.pop();
      Scheduler.resume(process);
      Scheduler.run();
      assert.strictEqual(process.status, "done");
    }

    it("id, name and named_table", () => {
      const table = newTable();

      assert.deepStrictEqual(info(table, "id"), table);
      assert.deepStrictEqual(info(table, "name"), tableName);
      assert.deepStrictEqual(info(table, "named_table"), isFalse);

      newTable([namedTable]);

      assert.deepStrictEqual(info(tableName, "id"), ets_whereis(tableName));
      assert.deepStrictEqual(info(tableName, "name"), tableName);
      assert.deepStrictEqual(info(tableName, "named_table"), isTrue);
    });

    it("name of a renamed table", () => {
      const table = newTable();
      ets_rename(table, newName);

      assert.deepStrictEqual(info(table, "name"), newName);
    });

    it("type, keypos and protection", () => {
      for (const type of TABLE_TYPES) {
        assert.deepStrictEqual(
          info(newTable([atom(type)]), "type"),
          atom(type),
        );
      }

      const table = newTable([tuple([atom("keypos"), integer(3)])]);
      assert.deepStrictEqual(info(table, "keypos"), integer(3));

      for (const protection of ["private", "protected", "public"]) {
        assert.deepStrictEqual(
          info(newTable([atom(protection)]), "protection"),
          atom(protection),
        );
      }
    });

    it("owner and node", () => {
      const table = newTable();

      assert.deepStrictEqual(info(table, "owner"), ERTS.INIT_PID);
      assert.deepStrictEqual(info(table, "node"), atom("hologram_client"));
    });

    it("heir", () => {
      const {process} = runInProcess(() => null);
      const heir = atom("heir");

      const table1 = newTable();
      const table2 = newTable([tuple([heir, process.pid])]);
      const table3 = newTable([tuple([heir, process.pid, integer(1)])]);

      assert.deepStrictEqual(info(table1, "heir"), atom("none"));
      assert.deepStrictEqual(info(table2, "heir"), process.pid);
      assert.deepStrictEqual(info(table3, "heir"), process.pid);

      // It stays after the process ends.
      endProcess(process);
      assert.deepStrictEqual(info(table2, "heir"), process.pid);
    });

    it("size", () => {
      for (const [type, expected] of [
        ["bag", 3],
        ["duplicate_bag", 4],
        ["ordered_set", 2],
        ["set", 2],
      ]) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(info(table, "size"), integer(0));

        ets_insert(
          table,
          Type.list([tuple([a]), tuple([a]), tuple([a, b]), tuple([b])]),
        );

        assert.deepStrictEqual(info(table, "size"), integer(expected));
      }
    });

    it("memory", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const emptyMemory = info(table, "memory");

        // Only on the client, the BEAM counts the table itself too
        assert.deepStrictEqual(emptyMemory, integer(0));

        ets_insert(table, tuple([a, Type.bitstring("x".repeat(1000))]));
        const memory = info(table, "memory");

        assert.isTrue(Type.isInteger(memory));
        assert.isTrue(memory > emptyMemory);

        // In words of 8 bytes, rounded up
        assert.deepStrictEqual(
          memory,
          integer(
            Math.ceil(ERTS.etsTables.find(table, "read").memorySize() / 8),
          ),
        );
      }
    });

    it("tuning settings", () => {
      const auto = pair("write_concurrency", "auto");
      const locks = fixedLocks(integer(200));
      const on = pair("write_concurrency", "true");
      const readOn = pair("read_concurrency", "true");

      const locksInfo = tuple([
        atom("debug_hash_fixed_number_of_locks"),
        integer(128),
      ]);

      // The rules for more combinations are tested in new/2.
      for (const [options, ...expected] of [
        [[], isFalse, isFalse, isFalse, isFalse],
        [[atom("compressed")], isTrue, isFalse, isFalse, isFalse],
        [[readOn], isFalse, isTrue, isFalse, isFalse],
        [[on], isFalse, isFalse, isTrue, isFalse],
        [[auto], isFalse, isFalse, atom("auto"), isTrue],
        [[locks], isFalse, isFalse, locksInfo, isTrue],
        [[atom("ordered_set"), on], isFalse, isFalse, isTrue, isTrue],
        [[atom("private"), readOn, on], isFalse, isFalse, isFalse, isFalse],
      ]) {
        const table = newTable(options);

        const result = [
          "compressed",
          "read_concurrency",
          "write_concurrency",
          "decentralized_counters",
        ].map((itemName) => info(table, itemName));

        assert.deepStrictEqual(result, expected);
      }
    });

    it("fixed, safe_fixed and safe_fixed_monotonic_time", () => {
      const fixationItems = [
        "fixed",
        "safe_fixed",
        "safe_fixed_monotonic_time",
      ];

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);

        for (const itemName of fixationItems) {
          assert.deepStrictEqual(info(table, itemName), isFalse);
        }

        ets_safe_fixtable(table, isTrue);
        ets_safe_fixtable(table, isTrue);

        const {process} = runInProcess(() => ets_safe_fixtable(table, isTrue));

        assert.deepStrictEqual(info(table, "fixed"), isTrue);

        const [timestamp, processes1] = Type.tupleToArray(
          info(table, "safe_fixed"),
        );

        const [monotonicTime, processes2] = Type.tupleToArray(
          info(table, "safe_fixed_monotonic_time"),
        );

        assert.strictEqual(Type.tupleSize(timestamp), 3);
        assert.isTrue(Type.tupleToArray(timestamp).every(Type.isInteger));
        assert.isTrue(Type.isInteger(monotonicTime));

        // The BEAM's order isn't defined, so the Elixir test sorts them.
        const expected = Type.list([
          tuple([ERTS.INIT_PID, integer(2)]),
          tuple([process.pid, integer(1)]),
        ]);

        assert.deepStrictEqual(processes1, expected);
        assert.deepStrictEqual(processes2, expected);

        endProcess(process);
        ets_safe_fixtable(table, isFalse);
        ets_safe_fixtable(table, isFalse);

        for (const itemName of fixationItems) {
          assert.deepStrictEqual(info(table, itemName), isFalse);
        }
      }
    });

    it("stats of an empty table", () => {
      const orderedSet = atom("ordered_set");
      const on = pair("write_concurrency", "true");

      const emptyStats = (lockCount) =>
        tuple([
          integer(256),
          float(0),
          float(0),
          float(0),
          integer(0),
          integer(0),
          integer(0),
          integer(lockCount),
        ]);

      for (const [options, expected] of [
        [[], emptyStats(1)],
        [[atom("bag")], emptyStats(1)],
        [[atom("duplicate_bag")], emptyStats(1)],
        [[on], emptyStats(64)],
        [[pair("write_concurrency", "auto")], emptyStats(64)],
        [[fixedLocks(integer(128))], emptyStats(128)],
        [[orderedSet], isFalse],
        [[orderedSet, on], tuple([integer(0), integer(1), integer(0)])],
      ]) {
        assert.deepStrictEqual(info(newTable(options), "stats"), expected);
      }
    });

    it("stats of a table with one key", () => {
      const set = newTable();
      ets_insert(set, tuple([a]));

      assert.deepStrictEqual(
        info(set, "stats"),
        tuple([
          integer(256),
          float(0.00390625),
          float(0.06237781047821045),
          float(0.06237781047821045),
          integer(0),
          integer(1),
          integer(0),
          integer(1),
        ]),
      );

      const bag = newTable([atom("bag")]);
      ets_insert(
        bag,
        Type.list([1, 2, 3].map((value) => tuple([a, integer(value)]))),
      );

      assert.deepStrictEqual(
        info(bag, "stats"),
        tuple([
          integer(256),
          float(0.01171875),
          float(0.18713343143463135),
          float(0.10804153978824615),
          integer(0),
          integer(3),
          integer(0),
          integer(1),
        ]),
      );
    });

    // The BEAM adds slots as the table grows, so the Elixir test checks only the shape.
    it("stats of a table with many keys", () => {
      const table = newTable();
      const keys = Array.from({length: 1000}, (_item, i) => integer(i));
      ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      const [
        slotCount,
        average,
        deviation,
        expectedDeviation,
        min,
        max,
        ...rest
      ] = Type.tupleToArray(info(table, "stats"));

      assert.deepStrictEqual(slotCount, integer(256));
      assert.deepStrictEqual(average, float(3.90625));
      assert.isTrue(Type.isFloat(deviation));
      assert.isTrue(Type.isFloat(expectedDeviation));
      assert.isTrue(min <= 3);
      assert.isTrue(max >= 4);
      assert.deepStrictEqual(rest, [integer(0), integer(1)]);
    });

    // The BEAM counts the deleted objects in the slots too, so the Elixir test checks only the number
    // of kept ones.
    it("stats of a fixed table with a deleted key", () => {
      const table = newTable();
      ets_insert(table, tuple([a]));
      ets_safe_fixtable(table, isTrue);
      ets_delete_2(table, a);

      assert.deepStrictEqual(
        info(table, "stats"),
        tuple([
          integer(256),
          float(0),
          float(0),
          float(0),
          integer(0),
          integer(0),
          integer(1),
          integer(1),
        ]),
      );

      ets_safe_fixtable(table, isFalse);

      assert.deepStrictEqual(
        Type.tupleGet(info(table, "stats"), 6),
        integer(0),
      );
    });

    // The BEAM starts such a table with more slots, so the Elixir test checks only the locks.
    it("stats of a table with more than 256 locks", () => {
      const stats = info(newTable([fixedLocks(integer(512))]), "stats");

      assert.deepStrictEqual(Type.tupleGet(stats, 0), integer(256));
      assert.deepStrictEqual(Type.tupleGet(stats, 7), integer(512));
    });

    it("binary", () => {
      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const table of [newTable(), privateTable]) {
        assert.deepStrictEqual(info(table, "binary"), Type.list());
      }
    });

    // Client-only: on the BEAM it prints the table to the VM's stdout.
    it("data", () => {
      assert.throws(
        () => info(newTable(), "data"),
        HologramInterpreterError,
        "the :data ETS info item is not yet implemented in Hologram",
      );

      try {
        info(newTable(), "data");
      } catch (error) {
        assert.isTrue(HologramInterpreterError.isUnported(error));
      }
    });

    it("a private table of another process", () => {
      const {process, result: table} = runInProcess(() =>
        newTable([atom("private")]),
      );

      assert.deepStrictEqual(info(table, "owner"), process.pid);
      assert.deepStrictEqual(info(table, "size"), integer(0));
    });

    // The item isn't looked at.
    it("returns :undefined if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const table of [tableName, deletedTable]) {
        for (const item of [atom("size"), atom("abc"), integer(1)]) {
          assert.deepStrictEqual(ets_info_2(table, item), atom("undefined"));
        }
      }
    });

    it("raises ArgumentError if the item isn't valid", () => {
      for (const item of [
        atom("abc"),
        atom("nil"),
        integer(1),
        Type.bitstring("size"),
        Type.list([atom("size")]),
      ]) {
        assertBoxedError(
          () => ets_info_2(newTable(), item),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid info item"),
        );
      }
    });

    // Only the first argument is reported, also when the item is wrong too.
    it("raises ArgumentError if the first argument can't be a table", () => {
      for (const [table, message] of [
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        for (const itemName of ["size", "abc", "binary"]) {
          assertBoxedError(
            () => info(table, itemName),
            "ArgumentError",
            buildArgumentErrorMsg(1, message),
          );
        }
      }
    });

    it("the binary item's error comes from safe_fixtable/2", () => {
      const infoPort = Interpreter.defineErlangFunction(
        "ets",
        "info",
        2,
        ets_info_2,
        false,
      );

      globalThis.Hologram.config.stacktraces = true;
      let error;

      try {
        infoPort(tableName, atom("binary"));
      } catch (caught) {
        error = caught;
      } finally {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => [
          frame.module,
          frame.function,
          frame.arityOrArgs,
        ]),
        [
          ["ets", "safe_fixtable", Type.list([tableName, isFalse])],
          ["erts_internal", "ets_info_binary", 1],
        ],
      );
    });

    it("raises ArgumentError if the item is binary and there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const table of [tableName, deletedTable]) {
        assertBoxedError(
          () => info(table, "binary"),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier does not refer to an existing ETS table",
          ),
        );
      }
    });
  });

  describe("insert/2", () => {
    it("one object", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object = tuple([a, integer(1)]);

        assertBoxedTrue(ets_insert(table, object));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
      }
    });

    it("list of objects", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object1 = tuple([a, integer(1)]);
        const object2 = tuple([b]);

        assertBoxedTrue(ets_insert(table, Type.list([object1, object2])));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object1]));
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([object2]));
      }
    });

    it("empty list", () => {
      assertBoxedTrue(ets_insert(newTable(), Type.list()));
    });

    it("named table", () => {
      newTable([namedTable]);

      assertBoxedTrue(ets_insert(tableName, tuple([a])));
      assert.deepStrictEqual(ets_lookup(tableName, a), Type.list([tuple([a])]));
    });

    it("objects with the same key", () => {
      const object1 = tuple([a, integer(1)]);
      const object2 = tuple([a, integer(2)]);

      for (const [type, expected] of [
        ["bag", [object1, object2]],
        ["duplicate_bag", [object1, object2, object1]],
        ["ordered_set", [object1]],
        ["set", [object1]],
      ]) {
        const objects = [object1, object2, object1];

        // In one list
        const table1 = newTable([atom(type)]);
        ets_insert(table1, Type.list(objects));
        assert.deepStrictEqual(ets_lookup(table1, a), Type.list(expected));

        // One by one
        const table2 = newTable([atom(type)]);
        objects.forEach((object) => ets_insert(table2, object));
        assert.deepStrictEqual(ets_lookup(table2, a), Type.list(expected));
      }
    });

    it("objects whose keys are references that differ only by trailing zero ID words", () => {
      const key1 = Type.reference("a@host", 1, [5]);
      const key2 = Type.reference("a@host", 1, [5, 0]);
      const object1 = tuple([key1, integer(1)]);
      const object2 = tuple([key2, integer(2)]);

      const table1 = newTableWith("set", [object1, object2]);
      assert.deepStrictEqual(ets_info_2(table1, atom("size")), integer(2));
      assert.deepStrictEqual(ets_lookup(table1, key1), Type.list([object1]));
      assert.deepStrictEqual(ets_lookup(table1, key2), Type.list([object2]));

      const table2 = newTableWith("ordered_set", [object1, object2]);
      assert.deepStrictEqual(ets_info_2(table2, atom("size")), integer(1));
      assert.deepStrictEqual(ets_lookup(table2, key1), Type.list([object2]));
      assert.deepStrictEqual(ets_lookup(table2, key2), Type.list([object2]));
    });

    it("keypos other than 1", () => {
      const table = newTable([tuple([atom("keypos"), integer(2)])]);
      const object = tuple([a, b]);

      assertBoxedTrue(ets_insert(table, object));
      assert.deepStrictEqual(ets_lookup(table, a), Type.list());
      assert.deepStrictEqual(ets_lookup(table, b), Type.list([object]));
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));

      assertBoxedTrue(ets_insert(table, tuple([a])));
      assert.deepStrictEqual(ets_lookup(table, a), Type.list([tuple([a])]));
    });

    it("raises ArgumentError if the table of another process isn't public", () => {
      for (const protection of ["protected", "private"]) {
        const {result: table} = runInProcess(() =>
          newTable([atom(protection)]),
        );

        assertBoxedError(
          () => ets_insert(table, tuple([a])),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier refers to an ETS table with insufficient access rights",
          ),
        );
      }
    });

    it("raises ArgumentError if there's no table with the name", () => {
      assertBoxedError(
        () => ets_insert(tableName, tuple([a])),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the table was deleted", () => {
      const table = newTable();
      ets_delete_1(table);

      assertBoxedError(
        () => ets_insert(table, tuple([a])),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the reference isn't a table's", () => {
      assertBoxedError(
        () => ets_insert(ERTS.uniqueReference(), tuple([a])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid table identifier"),
      );
    });

    it("raises ArgumentError if the first argument is neither an atom nor a reference", () => {
      assertBoxedError(
        () => ets_insert(integer(1), tuple([a])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom or a table identifier"),
      );
    });

    it("raises ArgumentError if the table is invalid, also with an empty list", () => {
      assertBoxedError(
        () => ets_insert(tableName, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if both arguments are invalid", () => {
      assertBoxedError(
        () => ets_insert(tableName, a),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "the table identifier does not refer to an existing ETS table"],
          [2, "not a tuple"],
        ]),
      );
    });

    it("raises ArgumentError if the object is an empty tuple", () => {
      assertBoxedError(
        () => ets_insert(newTable(), tuple([])),
        "ArgumentError",
        buildArgumentErrorMsg(2, "is an empty tuple"),
      );
    });

    it("raises ArgumentError if the second argument is neither a tuple nor a list", () => {
      assertBoxedError(
        () => ets_insert(newTable(), a),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if the list is improper or has an item that isn't a non-empty tuple, and inserts nothing", () => {
      const table = newTable();
      const object = tuple([a]);

      for (const objects of [
        Type.list([object, tuple([])]),
        Type.list([object, b]),
        Type.improperList([object, b]),
        Type.improperList([object, tuple([b])]),
      ]) {
        assertBoxedError(
          () => ets_insert(table, objects),
          "ArgumentError",
          buildArgumentErrorMsg(
            2,
            "not a non-empty tuple or a list of non-empty tuples",
          ),
        );

        assert.deepStrictEqual(ets_lookup(table, a), Type.list());
      }
    });

    it("raises ArgumentError if a tuple is smaller than keypos, and inserts nothing", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);

        for (const objects of [
          tuple([a]),
          Type.list([tuple([a, b]), tuple([a])]),
        ]) {
          assertBoxedError(
            () => ets_insert(table, objects),
            "ArgumentError",
            "argument error",
          );

          assert.deepStrictEqual(ets_lookup(table, b), Type.list());
        }
      }
    });

    // The Elixir test leaves out 4294967296, which is cut to 0 and crashes the VM.
    it("raises ArgumentError for any tuple if keypos is cut to a number below 1", () => {
      for (const type of TABLE_TYPES) {
        for (const keypos of [4294967295, 4294967296, 2147483648]) {
          const table = newTable([
            atom(type),
            tuple([atom("keypos"), integer(keypos)]),
          ]);

          for (const objects of [
            tuple([a, b]),
            Type.list([tuple([a]), tuple([b])]),
          ]) {
            assertBoxedError(
              () => ets_insert(table, objects),
              "ArgumentError",
              "argument error",
            );
          }

          assertBoxedTrue(ets_insert(table, Type.list()));
          assert.deepStrictEqual(ets_lookup(table, a), Type.list());
        }
      }
    });
  });

  describe("insert_new/2", () => {
    it("one object", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object = tuple([a, integer(1)]);

        assertBoxedTrue(ets_insert_new(table, object));
        assertBoxedFalse(ets_insert_new(table, object));
        assertBoxedFalse(ets_insert_new(table, tuple([a, integer(2)])));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
      }
    });

    it("list of objects", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object1 = tuple([a, integer(1)]);
        const object2 = tuple([b]);

        assertBoxedTrue(ets_insert_new(table, Type.list([object1, object2])));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object1]));
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([object2]));
      }
    });

    it("list with a taken key inserts nothing", () => {
      const stored = tuple([a, integer(1)]);
      const taken = tuple([a, integer(2)]);
      const other = tuple([b]);

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, stored);

        for (const objects of [[taken], [taken, other], [other, taken]]) {
          assertBoxedFalse(ets_insert_new(table, Type.list(objects)));
          assert.deepStrictEqual(ets_lookup(table, a), Type.list([stored]));
          assert.deepStrictEqual(ets_lookup(table, b), Type.list());
        }
      }
    });

    it("list with a repeated key", () => {
      const object1 = tuple([a, integer(1)]);
      const object2 = tuple([a, integer(2)]);

      for (const [type, expected] of [
        ["bag", [object1, object2]],
        ["duplicate_bag", [object1, object2, object1]],
        ["ordered_set", [object1]],
        ["set", [object1]],
      ]) {
        const table = newTable([atom(type)]);
        const objects = Type.list([object1, object2, object1]);

        assertBoxedTrue(ets_insert_new(table, objects));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list(expected));
      }
    });

    it("empty list", () => {
      for (const type of TABLE_TYPES) {
        assertBoxedTrue(ets_insert_new(newTable([atom(type)]), Type.list()));
      }
    });

    it("keys that are equal but not strictly equal", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([integer(1)]));

        assert.deepStrictEqual(
          ets_insert_new(table, tuple([float(1.0)])),
          Type.boolean(type !== "ordered_set"),
        );
        assert.deepStrictEqual(
          ets_lookup(table, integer(1)),
          Type.list([tuple([integer(1)])]),
        );
      }
    });

    it("key deleted from a fixed table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object = tuple([a, integer(2)]);
        ets_insert(table, tuple([a, integer(1)]));
        ets_safe_fixtable(table, Type.boolean(true));
        ets_delete_2(table, a);

        assertBoxedTrue(ets_insert_new(table, object));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
      }
    });

    it("keypos other than 1", () => {
      const table = newTable([tuple([atom("keypos"), integer(2)])]);

      assertBoxedTrue(ets_insert_new(table, tuple([a, b])));
      assertBoxedTrue(ets_insert_new(table, tuple([a, a])));
      assertBoxedFalse(ets_insert_new(table, tuple([b, b])));
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));

      assertBoxedTrue(ets_insert_new(table, tuple([a])));
      assert.deepStrictEqual(ets_lookup(table, a), Type.list([tuple([a])]));
    });

    it("raises ArgumentError if the second argument is invalid, also with a taken key, and inserts nothing", () => {
      const notTuples = "not a non-empty tuple or a list of non-empty tuples";
      const taken = tuple([a]);
      const other = tuple([b]);

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, taken);

        for (const [objects, message] of [
          [tuple([]), "is an empty tuple"],
          [a, "not a tuple"],
          [Type.list([other, tuple([])]), notTuples],
          [Type.list([taken, a]), notTuples],
          [Type.improperList([other, a]), notTuples],
          [Type.improperList([taken, other]), notTuples],
        ]) {
          assertBoxedError(
            () => ets_insert_new(table, objects),
            "ArgumentError",
            buildArgumentErrorMsg(2, message),
          );

          assert.deepStrictEqual(ets_lookup(table, b), Type.list());
        }
      }
    });

    it("raises ArgumentError if a tuple is smaller than keypos, and inserts nothing", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);

        for (const objects of [
          tuple([a]),
          Type.list([tuple([a, b]), tuple([a])]),
        ]) {
          assertBoxedError(
            () => ets_insert_new(table, objects),
            "ArgumentError",
            "argument error",
          );

          assert.deepStrictEqual(ets_lookup(table, b), Type.list());
        }
      }
    });

    it("raises ArgumentError if the table can't be written, also with an empty list", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private", "protected"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        for (const objects of [tuple([a]), Type.list()]) {
          assertBoxedError(
            () => ets_insert_new(table, objects),
            "ArgumentError",
            buildArgumentErrorMsg(1, message),
          );
        }

        assertBoxedError(
          () => ets_insert_new(table, a),
          "ArgumentError",
          buildMultiArgumentErrorMsg([
            [1, message],
            [2, "not a tuple"],
          ]),
        );
      }
    });
  });

  describe("internal_delete_all/2", () => {
    const undefinedAtom = atom("undefined");

    it("deletes all objects and returns their number", () => {
      for (const [type, count] of [
        ["bag", 3],
        ["duplicate_bag", 4],
        ["ordered_set", 2],
        ["set", 2],
      ]) {
        const table = newTable([atom(type)]);
        const object1 = tuple([a, integer(1)]);
        const object2 = tuple([a, integer(2)]);
        const object3 = tuple([b, integer(1)]);
        ets_insert(table, Type.list([object1, object2, object1, object3]));

        assert.deepStrictEqual(
          ets_internal_delete_all(table, undefinedAtom),
          integer(count),
        );

        assert.deepStrictEqual(ets_first(table), endOfTable);
        assert.deepStrictEqual(ets_info_2(table, atom("size")), integer(0));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list());
      }
    });

    it("empty table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);

        assert.deepStrictEqual(
          ets_internal_delete_all(table, undefinedAtom),
          integer(0),
        );
      }
    });

    it("an object inserted again", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const object = tuple([a, integer(2)]);
        ets_insert(table, tuple([a, integer(1)]));
        ets_internal_delete_all(table, undefinedAtom);
        ets_insert(table, object);

        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
      }
    });

    it("a walk of a fixed table goes on from a deleted key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([tuple([a]), tuple([b])]));
        ets_safe_fixtable(table, isTrue);
        const key = ets_first(table);

        assert.deepStrictEqual(
          ets_internal_delete_all(table, undefinedAtom),
          integer(2),
        );

        assert.deepStrictEqual(ets_info_2(table, atom("size")), integer(0));
        assert.deepStrictEqual(ets_next(table, key), endOfTable);
      }
    });

    it("named table", () => {
      newTable([namedTable]);
      ets_insert(tableName, tuple([a]));

      assert.deepStrictEqual(
        ets_internal_delete_all(tableName, undefinedAtom),
        integer(1),
      );

      assertBoxedFalse(ets_member(tableName, a));
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));
      ets_insert(table, tuple([a]));

      assert.deepStrictEqual(
        ets_internal_delete_all(table, undefinedAtom),
        integer(1),
      );

      assertBoxedFalse(ets_member(table, a));
    });

    it("raises ArgumentError if the table can't be written", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private", "protected"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_internal_delete_all(table, undefinedAtom),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("internal_select_delete/2", () => {
    const any = atom("_");
    const c = atom("c");
    const one = integer(1);
    const var1 = atom("$1");
    const var2 = atom("$2");

    const objectA = tuple([a, integer(1)]);
    const objectB = tuple([b, integer(2)]);
    const objectC = tuple([c, integer(3)]);
    const objects = [objectB, objectC, objectA];

    // A clause with one body expression.
    function clause(head, body = isTrue, guards = []) {
      return tuple([head, Type.list(guards), Type.list([body])]);
    }

    // Checks the number of deleted objects and the ones left in each type of table.
    function assertDeleted(stored, clauses, count, left, options = []) {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, stored, options);

        assert.deepStrictEqual(
          ets_internal_select_delete(table, Type.list(clauses)),
          integer(count),
        );

        assertLeft(table, left);
      }
    }

    it("deletes nothing", () => {
      assertDeleted([], [clause(any)], 0, []);
      assertDeleted(objects, [], 0, objects);
      assertDeleted(objects, [clause(tuple([any, integer(4)]))], 0, objects);
      assertDeleted(objects, [clause(tuple([a, integer(4)]))], 0, objects);
      assertDeleted(objects, [clause(tuple([]))], 0, objects);
    });

    it("deletes all objects", () => {
      assertDeleted(objects, [clause(any)], 3, []);
      assertDeleted(objects, [clause(tuple([any, any]))], 3, []);
    });

    it("deletes only the objects whose body gives true", () => {
      const head = tuple([any, var2]);

      for (const body of [one, isFalse, var2, tuple([atom("hd"), var2])]) {
        assertDeleted(objects, [clause(head, body)], 0, objects);
      }

      assertDeleted(objects, [clause(head, tuple([atom(">"), var2, one]))], 2, [
        objectA,
      ]);
    });

    it("the first clause that matches decides", () => {
      assertDeleted(
        objects,
        [clause(tuple([b, any]), isFalse), clause(any)],
        2,
        [objectB],
      );
    });

    it("a guard", () => {
      assertDeleted(
        objects,
        [
          clause(tuple([var1, var2]), isTrue, [
            tuple([atom("<"), var2, integer(3)]),
          ]),
        ],
        2,
        [objectC],
      );
    });

    it("bound keys", () => {
      assertDeleted(objects, [clause(tuple([b, any]))], 1, [objectA, objectC]);

      assertDeleted(
        objects,
        [clause(tuple([c, any])), clause(tuple([a, any]))],
        2,
        [objectB],
      );
    });

    it("keypos other than 1", () => {
      const keypos = tuple([atom("keypos"), integer(2)]);

      assertDeleted(
        objects,
        [clause(tuple([any, integer(3)]))],
        1,
        [objectA, objectB],
        [keypos],
      );
    });

    it("keeps the other objects of a key in their order", () => {
      const stored = [3, 1, 2, 1].map((number) => tuple([a, integer(number)]));

      for (const [type, count] of [
        ["bag", 1],
        ["duplicate_bag", 2],
      ]) {
        for (const key of [a, any]) {
          const table = newTableWith(type, stored);

          assert.deepStrictEqual(
            ets_internal_select_delete(
              table,
              Type.list([clause(tuple([key, one]))]),
            ),
            integer(count),
          );

          assert.deepStrictEqual(
            ets_lookup(table, a),
            Type.list([tuple([a, integer(3)]), tuple([a, integer(2)])]),
          );

          assertLeft(table, [stored[0], stored[2]]);
        }
      }
    });

    it("a walk of a fixed table goes on from a deleted key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);
        ets_safe_fixtable(table, isTrue);
        const key = ets_first(table);
        const nextKey = ets_next(table, key);

        assert.deepStrictEqual(
          ets_internal_select_delete(
            table,
            Type.list([clause(tuple([key, any]))]),
          ),
          one,
        );

        assert.deepStrictEqual(ets_info_2(table, atom("size")), integer(2));
        assertBoxedFalse(ets_member(table, key));
        assert.deepStrictEqual(ets_next(table, key), nextKey);
      }
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));
      ets_insert(table, objectA);

      assert.deepStrictEqual(
        ets_internal_select_delete(table, Type.list([clause(any)])),
        one,
      );

      assertBoxedFalse(ets_member(table, a));
    });

    it("raises for a bad match spec and deletes nothing, also when the table is empty", () => {
      let deep = Type.list();

      for (let i = 0; i < 20_000; ++i) {
        deep = Type.list([deep]);
      }

      const message = buildArgumentErrorMsg(
        2,
        "not a valid match specification",
      );

      const limitMessage = `a system limit has been reached due to ${message.replace("were found ", "")}`;

      for (const type of TABLE_TYPES) {
        for (const stored of [[], objects]) {
          const table = newTableWith(type, stored);

          for (const [spec, errorType, errorMessage] of [
            [a, "ArgumentError", message],
            [Type.improperList([clause(any), a]), "ArgumentError", message],
            [
              Type.list([clause(any), clause(any, tuple([one]))]),
              "ArgumentError",
              message,
            ],
            [
              Type.list([clause(any), clause(any, deep)]),
              "SystemLimitError",
              limitMessage,
            ],
          ]) {
            assertBoxedError(
              () => ets_internal_select_delete(table, spec),
              errorType,
              errorMessage,
            );
          }

          assertLeft(table, stored);
        }
      }
    });

    // The match spec is wrong too, but only the table is reported.
    it("raises ArgumentError if the table can't be written", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private", "protected"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [one, "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_internal_select_delete(table, a),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace(
        "ets",
        Erlang_Ets,
        "internal_select_delete",
        [tableName, Type.list()],
        "_select",
        4,
      );
    });
  });

  describe("is_compiled_ms/1", () => {
    const spec = Type.list([
      tuple([atom("$1"), Type.list(), Type.list([atom("$1")])]),
    ]);

    it("is true for a compiled match spec", () => {
      assertBoxedTrue(ets_is_compiled_ms(ets_match_spec_compile(spec)));
    });

    it("is true for a copy of a compiled match spec", () => {
      const compiled = ets_match_spec_compile(spec);

      const copy = Erlang["binary_to_term/1"](
        Erlang["term_to_binary/1"](compiled),
      );

      assertBoxedTrue(ets_is_compiled_ms(copy));
      assertBoxedTrue(ets_is_compiled_ms(compiled));
    });

    it("is false for any other term", () => {
      const compiledPattern = Erlang_Binary["compile_pattern/1"](
        Type.bitstring("a"),
      );

      for (const term of [
        Erlang["make_ref/0"](),
        Type.tupleGet(compiledPattern, 1),
        newTable(),
        spec,
        Type.list(),
        a,
      ]) {
        assertBoxedFalse(ets_is_compiled_ms(term));
      }
    });
  });

  describe("last/1", () => {
    it("empty table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(ets_last(table), endOfTable);

        ets_insert(table, tuple([a]));
        ets_delete_2(table, a);
        assert.deepStrictEqual(ets_last(table), endOfTable);
      }
    });

    it("one key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, tuple([a, b]));

        assert.deepStrictEqual(ets_last(table), b);
      }
    });

    it("several objects with the key", () => {
      const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list(objects));

        assert.deepStrictEqual(ets_last(table), a);
      }
    });

    it("several keys in an ordered set", () => {
      const table = newTable([atom("ordered_set")]);
      const keys = [b, integer(2), Type.bitstring("c"), float(1.0), a];
      ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      assert.deepStrictEqual(ets_last(table), Type.bitstring("c"));
    });

    it("several keys in a table that isn't an ordered set", () => {
      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        const objects = [tuple([a]), tuple([b]), tuple([integer(1)])];
        ets_insert(table, Type.list(objects));

        // Only an ordered set has a last key of its own.
        assert.deepStrictEqual(ets_last(table), ets_first(table));
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        assert.deepStrictEqual(ets_last(table), a);
      }
    });

    it("raises ArgumentError if the table of another process is private", () => {
      const {result: table} = runInProcess(() => newTable([atom("private")]));

      assertBoxedError(
        () => ets_last(table),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights",
        ),
      );
    });

    it("raises ArgumentError if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const [table, message] of [
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_last(table),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("last_lookup/1", () => {
    it("empty table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(ets_last_lookup(table), endOfTable);

        ets_insert(table, tuple([a]));
        ets_delete_2(table, a);
        assert.deepStrictEqual(ets_last_lookup(table), endOfTable);
      }
    });

    it("one key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, tuple([a, b]));

        assert.deepStrictEqual(
          ets_last_lookup(table),
          tuple([b, Type.list([tuple([a, b])])]),
        );
      }
    });

    it("several objects with the key", () => {
      const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list(objects));

        assert.deepStrictEqual(
          ets_last_lookup(table),
          tuple([a, Type.list(objects)]),
        );
      }
    });

    it("several keys in an ordered set", () => {
      const table = newTable([atom("ordered_set")]);
      const keys = [b, integer(2), Type.bitstring("c"), float(1.0), a];
      ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      assert.deepStrictEqual(
        ets_last_lookup(table),
        tuple([Type.bitstring("c"), Type.list([tuple([Type.bitstring("c")])])]),
      );
    });

    it("several keys in a table that isn't an ordered set", () => {
      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        const objects = [tuple([a]), tuple([b]), tuple([integer(1)])];
        ets_insert(table, Type.list(objects));

        // Only an ordered set has a last key of its own.
        assert.deepStrictEqual(ets_last_lookup(table), ets_first_lookup(table));
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        assert.deepStrictEqual(
          ets_last_lookup(table),
          tuple([a, Type.list([tuple([a])])]),
        );
      }
    });

    it("raises ArgumentError if the table of another process is private", () => {
      const {result: table} = runInProcess(() => newTable([atom("private")]));

      assertBoxedError(
        () => ets_last_lookup(table),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights",
        ),
      );
    });

    it("raises ArgumentError if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const [table, message] of [
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_last_lookup(table),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("lookup/2", () => {
    it("missing key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(ets_lookup(table, a), Type.list());

        ets_insert(table, tuple([b]));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list());
      }
    });

    it("keys that are equal but not strictly equal", () => {
      const object1 = tuple([integer(1), a]);
      const object2 = tuple([float(1.0), b]);

      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([object1, object2]));

        assert.deepStrictEqual(
          ets_lookup(table, integer(1)),
          Type.list([object1]),
        );

        assert.deepStrictEqual(
          ets_lookup(table, float(1.0)),
          Type.list([object2]),
        );
      }

      const table = newTable([atom("ordered_set")]);
      ets_insert(table, Type.list([object1, object2]));

      assert.deepStrictEqual(
        ets_lookup(table, integer(1)),
        Type.list([object2]),
      );

      assert.deepStrictEqual(
        ets_lookup(table, float(1.0)),
        Type.list([object2]),
      );
    });

    it("a later insert doesn't change the returned list", () => {
      const table = newTable([atom("duplicate_bag")]);
      ets_insert(table, tuple([a]));

      const result = ets_lookup(table, a);
      ets_insert(table, tuple([a]));

      assert.deepStrictEqual(result, Type.list([tuple([a])]));
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        assert.deepStrictEqual(ets_lookup(table, a), Type.list([tuple([a])]));
      }
    });

    it("raises ArgumentError if the table of another process is private", () => {
      const {result: table} = runInProcess(() => newTable([atom("private")]));

      assertBoxedError(
        () => ets_lookup(table, a),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier refers to an ETS table with insufficient access rights",
        ),
      );
    });

    it("raises ArgumentError if there's no table with the name", () => {
      assertBoxedError(
        () => ets_lookup(tableName, a),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the table was deleted", () => {
      const table = newTable();
      ets_delete_1(table);

      assertBoxedError(
        () => ets_lookup(table, a),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the reference isn't a table's", () => {
      assertBoxedError(
        () => ets_lookup(ERTS.uniqueReference(), a),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid table identifier"),
      );
    });

    it("raises ArgumentError if the first argument is neither an atom nor a reference", () => {
      assertBoxedError(
        () => ets_lookup(integer(1), a),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom or a table identifier"),
      );
    });
  });

  // Each case runs with 3 and with 4 args, since the functions differ only for a missing key.
  describe("lookup_element/3 and lookup_element/4", () => {
    const myDefault = atom("my_default");

    const VARIANTS = [
      ets_lookup_element_3,
      (table, key, position) =>
        ets_lookup_element_4(table, key, position, myDefault),
    ];

    it("gives the element, or a list of them in a bag", () => {
      const [one, two, three, four] = [1, 2, 3, 4].map((value) =>
        integer(value),
      );
      const bagObjects = [
        tuple([a, two]),
        tuple([a, one, three]),
        tuple([a, two]),
      ];

      for (const [type, objects, expected] of [
        ["bag", bagObjects, Type.list([two, one])],
        ["duplicate_bag", bagObjects, Type.list([two, one, two])],
        ["ordered_set", [tuple([a, two])], two],
        ["set", [tuple([a, two])], two],
      ]) {
        for (const lookupElement of VARIANTS) {
          const table = newTable([atom(type)]);
          ets_insert(table, Type.list([tuple([b, four]), ...objects]));

          assert.deepStrictEqual(lookupElement(table, a, two), expected);

          // The BEAM cuts the position to 32 bits.
          assert.deepStrictEqual(
            lookupElement(table, a, integer(2n ** 32n + 2n)),
            expected,
          );
        }
      }
    });

    it("the key's own position", () => {
      const key = integer(1);

      for (const [type, expected] of [
        ["bag", Type.list([key])],
        ["duplicate_bag", Type.list([key])],
        ["ordered_set", key],
        ["set", key],
      ]) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, tuple([a, key]));

        for (const lookupElement of VARIANTS) {
          assert.deepStrictEqual(
            lookupElement(table, key, integer(2)),
            expected,
          );
        }
      }
    });

    it("missing key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([b, integer(1)]));

        // The default comes back even when no object could have the position.
        for (const value of [1n, 3n, 2n ** 31n, 2n ** 59n - 1n]) {
          const position = integer(value);

          assert.deepStrictEqual(
            ets_lookup_element_4(table, a, position, myDefault),
            myDefault,
          );

          assertBoxedError(
            () => ets_lookup_element_3(table, a, position),
            "ArgumentError",
            buildArgumentErrorMsg(2, "not a key that exists in the table"),
          );
        }
      }
    });

    it("raises ArgumentError if the position is bad, whether the key is there or not", () => {
      const sizeMessage = "position is greater than the size of the object";

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([a, integer(1)]));

        for (const [position, message] of [
          [integer(0), "out of range"],
          [integer(-1), "out of range"],
          [integer(-(2n ** 70n)), "out of range"],
          [float(2.0), "not an integer"],
          [b, "not an integer"],
          [integer(2n ** 59n), sizeMessage],
          [integer(2n ** 70n), sizeMessage],
        ]) {
          for (const key of [a, b]) {
            for (const lookupElement of VARIANTS) {
              assertBoxedError(
                () => lookupElement(table, key, position),
                "ArgumentError",
                buildArgumentErrorMsg(3, message),
              );
            }
          }
        }
      }
    });

    // A position of 2 ** 32 is cut to 0, which crashes the VM, so the Elixir test doesn't have it.
    it("raises ArgumentError if an object with the key doesn't have the position", () => {
      const small = tuple([a, integer(1)]);
      const large = tuple([a, integer(1), integer(2)]);

      for (const [type, objects] of [
        ["bag", [large, small]],
        ["duplicate_bag", [large, small]],
        ["ordered_set", [small]],
        ["set", [small]],
      ]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list(objects));

        for (const position of [
          3n,
          2n ** 31n,
          2n ** 32n,
          2n ** 32n + 3n,
          2n ** 59n - 1n,
        ]) {
          for (const lookupElement of VARIANTS) {
            assertBoxedError(
              () => lookupElement(table, a, integer(position)),
              "ArgumentError",
              buildArgumentErrorMsg(
                3,
                "position is greater than the size of the object",
              ),
            );
          }
        }
      }
    });

    it("raises ArgumentError if the table can't be read", () => {
      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        for (const lookupElement of VARIANTS) {
          assertBoxedError(
            () => lookupElement(table, a, integer(1)),
            "ArgumentError",
            buildArgumentErrorMsg(1, message),
          );

          assertBoxedError(
            () => lookupElement(table, a, integer(0)),
            "ArgumentError",
            buildMultiArgumentErrorMsg([
              [1, message],
              [3, "out of range"],
            ]),
          );
        }
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      for (const args of [
        [tableName, a, integer(1)],
        [tableName, a, integer(1), b],
      ]) {
        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          "lookup_element",
          args,
          "_lookup_element",
          1,
        );
      }
    });
  });

  describe("match/1, match/3, match_object/1 and match_object/3", () => {
    const any = atom("_");
    const k = atom("k");
    const nil = Type.list();
    const one = integer(1);
    const two = integer(2);
    const three = integer(3);
    const var1 = atom("$1");
    const var2 = atom("$2");
    const zero = integer(0);

    const functions = [
      [ets_match_3, ets_match_1],
      [ets_match_object_3, ets_match_object_1],
    ];

    const objects = [tuple([b, two]), tuple([three, b]), tuple([a, one])];

    const sort = (terms) => terms.toSorted(Interpreter.compareTerms);

    // The batches of a match with a limit, as arrays, given the function for the later ones and the
    // result of the first call.
    function batches(continueFun, result) {
      const all = [];

      while (result !== endOfTable) {
        const [batch, continuation] = result;

        all.push(Type.listToArray(batch));
        result = continueFun(continuation);
      }

      return all;
    }

    it("goes through the whole table", () => {
      const pattern = tuple([var2, var1]);

      const vars = [
        [b, three],
        [one, a],
        [two, b],
      ].map((items) => Type.list(items));

      const sortedObjects = [
        tuple([three, b]),
        tuple([a, one]),
        tuple([b, two]),
      ];

      for (const type of TABLE_TYPES) {
        for (const [limit, sizes] of [
          [1, [1, 1, 1]],
          [2, [2, 1]],
          [3, [3]],
          [4, [3]],
        ]) {
          const table = newTableWith(type, objects);

          for (const [[fun, continueFun], expected] of [
            [functions[0], vars],
            [functions[1], sortedObjects],
          ]) {
            const result = batches(
              continueFun,
              fun(table, pattern, integer(limit)),
            );

            assert.deepStrictEqual(
              result.map((batch) => batch.length),
              sizes,
            );

            if (type === "ordered_set") {
              assert.deepStrictEqual(result.flat(), expected);
            } else {
              assert.deepStrictEqual(sort(result.flat()), sort(expected));
            }
          }
        }
      }
    });

    it("the continuations of an ordered set", () => {
      const table = newTableWith("ordered_set", objects);
      const pattern = tuple([any, var1]);

      for (const [[fun, continueFun], batch1, batch2] of [
        [functions[0], [Type.list([b])], [Type.list([one])]],
        [functions[1], [tuple([three, b])], [tuple([a, one])]],
      ]) {
        const result1 = fun(table, pattern, one);
        const result2 = continueFun(result1[1]);

        assertBatch(result1, batch1, [
          table,
          three,
          nil,
          one,
          null,
          nil,
          zero,
          zero,
        ]);

        assertBatch(result2, batch2, [
          table,
          a,
          nil,
          one,
          null,
          nil,
          zero,
          zero,
        ]);
      }
    });

    it("the continuations of several objects with the bound key", () => {
      const stored = Array.from({length: 5}, (_item, i) =>
        tuple([k, integer(i + 1)]),
      );

      const vars = stored.map((object) => Type.list([object[1]]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTableWith(type, [...stored, tuple([a, one])]);

        for (const [[fun, continueFun], [m1, m2, m3, m4, m5]] of [
          [functions[0], vars],
          [functions[1], stored],
        ]) {
          const result1 = fun(table, tuple([k, var1]), two);
          const result2 = continueFun(result1[1]);

          assertBatch(
            result1,
            [m4, m5],
            [table, integer(-1), two, null, Type.list([m1, m2, m3]), three],
          );

          assertBatch(
            result2,
            [m2, m3],
            [table, integer(-1), two, null, Type.list([m1]), one],
          );

          assert.deepStrictEqual(
            continueFun(result2[1]),
            tuple([Type.list([m1]), endOfTable]),
          );
        }
      }
    });

    it("nothing matches", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);

        for (const pattern of [
          tuple([any, integer(4)]),
          tuple([a, two]),
          tuple([]),
          nil,
        ]) {
          for (const [fun] of functions) {
            assert.strictEqual(fun(table, pattern, one), endOfTable);
          }
        }
      }
    });

    it("the end of the table", () => {
      for (const [, continueFun] of functions) {
        assert.strictEqual(continueFun(endOfTable), endOfTable);
      }
    });

    it("raises ArgumentError if a map key in the pattern is a variable", () => {
      const pattern = tuple([any, Type.map([[var1, one]])]);

      for (const type of TABLE_TYPES) {
        for (const [fun] of functions) {
          assertBoxedError(
            () => fun(newTableWith(type, objects), pattern, one),
            "ArgumentError",
            "argument error",
          );
        }
      }
    });

    it("raises ArgumentError if the table can't be read", () => {
      for (const [fun] of functions) {
        assertBoxedError(
          () => fun(tableName, any, one),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier does not refer to an existing ETS table",
          ),
        );
      }
    });

    it("raises ArgumentError for a bad limit", () => {
      for (const type of TABLE_TYPES) {
        for (const [fun] of functions) {
          assertBoxedError(
            () => fun(newTableWith(type, objects), any, zero),
            "ArgumentError",
            buildArgumentErrorMsg(3, "out of range"),
          );
        }
      }
    });

    it("raises ArgumentError for a term that isn't a continuation", () => {
      for (const [, continueFun] of functions) {
        for (const term of [a, tuple([newTable()])]) {
          assertBoxedError(
            () => continueFun(term),
            "ArgumentError",
            buildArgumentErrorMsg(1, "invalid continuation"),
          );
        }
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      for (const name of ["match", "match_object"]) {
        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          name,
          [a],
          "_select_continue",
          2,
        );

        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          name,
          [tableName, any, one],
          "_select_limit",
          4,
        );
      }
    });
  });

  describe("match/2 and match_object/2", () => {
    const any = atom("_");
    const c = atom("c");
    const one = integer(1);
    const two = integer(2);
    const var1 = atom("$1");
    const var2 = atom("$2");

    const objectA = tuple([a, one]);
    const objectB = tuple([b, two]);
    const objectC = tuple([c, integer(3)]);
    const objects = [objectB, objectC, objectA];

    // Checks the variables match/2 gives and the objects match_object/2 gives in each type of table.
    // They're in key order only in an ordered set.
    function assertMatched(stored, pattern, expectedVars, expectedObjects) {
      const sort = (terms) => terms.toSorted(Interpreter.compareTerms);

      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, stored);

        for (const [fun, expected] of [
          [ets_match, expectedVars.map((vars) => Type.list(vars))],
          [ets_match_object, expectedObjects],
        ]) {
          const result = fun(table, pattern);
          assert.isTrue(Type.isProperList(result));

          const results = Type.listToArray(result);

          if (type === "ordered_set") {
            assert.deepStrictEqual(results, expected);
          } else {
            assert.deepStrictEqual(sort(results), sort(expected));
          }
        }
      }
    }

    it("variables out of order and a wildcard", () => {
      const object1 = tuple([a, one, two, b]);
      const object2 = tuple([c, integer(3), integer(4), b]);

      assertMatched(
        [object2, objectB, object1],
        tuple([atom("$3"), any, var1, var2]),
        [
          [two, b, a],
          [integer(4), b, c],
        ],
        [object1, object2],
      );
    });

    it("a wildcard alone", () => {
      assertMatched(objects, any, [[], [], []], [objectA, objectB, objectC]);
    });

    it("a repeated variable", () => {
      const same1 = tuple([a, a]);
      const same2 = tuple([one, one]);

      assertMatched(
        [same1, objectB, same2],
        tuple([var1, var1]),
        [[one], [a]],
        [same2, same1],
      );
    });

    it("a bound key", () => {
      assertMatched(objects, tuple([b, var1]), [[two]], [objectB]);
    });

    it("several objects with the bound key", () => {
      for (const [type, numbers] of [
        ["bag", [3, 1]],
        ["duplicate_bag", [3, 1, 3]],
      ]) {
        const table = newTableWith(type, [
          objectB,
          ...[3, 1, 3].map((number) => tuple([a, integer(number)])),
        ]);

        assert.deepStrictEqual(
          ets_match(table, tuple([a, var1])),
          Type.list(numbers.map((number) => Type.list([integer(number)]))),
        );

        assert.deepStrictEqual(
          ets_match_object(table, tuple([a, any])),
          Type.list(numbers.map((number) => tuple([a, integer(number)]))),
        );
      }
    });

    it("nothing matches", () => {
      for (const pattern of [
        tuple([any, integer(4)]),
        tuple([a, two]),
        tuple([any]),
        tuple([]),
        Type.list(),
        a,
        atom("$$"),
        atom("$_"),
      ]) {
        assertMatched(objects, pattern, [], []);
      }
    });

    it("empty table", () => {
      assertMatched([], any, [], []);
      assertMatched([], tuple([a, var1]), [], []);
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() =>
          newTableWith("set", [objectA], [atom(protection)]),
        );

        assert.deepStrictEqual(
          ets_match(table, tuple([var1, var2])),
          Type.list([Type.list([a, one])]),
        );

        assert.deepStrictEqual(
          ets_match_object(table, any),
          Type.list([objectA]),
        );
      }
    });

    it("raises ArgumentError if a map key in the pattern is a variable", () => {
      const pattern = tuple([any, Type.map([[var1, one]])]);

      for (const type of TABLE_TYPES) {
        for (const stored of [[], objects]) {
          const table = newTableWith(type, stored);

          for (const fun of [ets_match, ets_match_object]) {
            assertBoxedError(
              () => fun(table, pattern),
              "ArgumentError",
              "argument error",
            );
          }
        }
      }
    });

    // The pattern is wrong too, but only the table is reported.
    it("raises ArgumentError if the table can't be read", () => {
      const pattern = tuple([any, Type.map([[var1, one]])]);

      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [one, "not an atom or a table identifier"],
      ]) {
        for (const fun of [ets_match, ets_match_object]) {
          assertBoxedError(
            () => fun(table, pattern),
            "ArgumentError",
            buildArgumentErrorMsg(1, message),
          );
        }
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      for (const name of ["match", "match_object"]) {
        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          name,
          [tableName, any],
          "_select",
          4,
        );
      }
    });
  });

  describe("match_spec_compile/1", () => {
    const any = atom("_");
    const one = integer(1);

    const bodySpec = (...body) =>
      Type.list([tuple([any, Type.list(), Type.list(body)])]);

    it("gives a new reference each time", () => {
      const ref1 = ets_match_spec_compile(bodySpec(one));
      const ref2 = ets_match_spec_compile(bodySpec(one));

      assert.isTrue(Type.isReference(ref1));
      assert.isTrue(Type.isReference(ref2));
      assert.isFalse(Interpreter.isStrictlyEqual(ref1, ref2));
    });

    it("raises ArgumentError if the match spec is not valid", () => {
      const validClause = Type.listHead(bodySpec(one));

      for (const spec of [
        Type.list(),
        a,
        Type.improperList([validClause, a]),
        Type.list([tuple([any, Type.list()])]),
        bodySpec(tuple([one])),
        ets_match_spec_compile(bodySpec(one)),
      ]) {
        assertBoxedError(
          () => ets_match_spec_compile(spec),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid match specification"),
        );
      }
    });

    it("raises SystemLimitError if the match spec is nested too deep", () => {
      let deep = Type.list();

      for (let i = 0; i < 20_000; ++i) {
        deep = Type.list([deep]);
      }

      const message = buildArgumentErrorMsg(
        1,
        "not a valid match specification",
      ).replace("were found ", "");

      assertBoxedError(
        () => ets_match_spec_compile(bodySpec(deep)),
        "SystemLimitError",
        `a system limit has been reached due to ${message}`,
      );
    });

    // Client-only: the test looks into the client's registry of compiled match specs.
    it("releases the compiled match specs that are no longer in memory", async () => {
      ERTS.matchSpecRegistry.clear();
      const held = ets_match_spec_compile(bodySpec(one));

      (() => {
        for (let i = 0; i < 100; i++) {
          ets_match_spec_compile(bodySpec(one));
        }
      })();

      await collectGarbage();

      assert.equal(ERTS.matchSpecRegistry.size, 1);
      assertBoxedTrue(ets_is_compiled_ms(held));
    });
  });

  describe("match_spec_run_r/3", () => {
    const [c, d, x] = ["c", "d", "x"].map((name) => atom(name));
    const [one, two, three] = [1, 2, 3].map((value) => integer(value));
    const var1 = atom("$1");

    const compile = (head, guards, result) =>
      ets_match_spec_compile(
        Type.list([tuple([head, Type.list(guards), Type.list([result])])]),
      );

    // Gives the second element of the pairs whose first element is above 1.
    const compilePairs = () =>
      compile(
        tuple([var1, atom("$2")]),
        [tuple([atom(">"), var1, one])],
        atom("$2"),
      );

    const pairs = Type.list([
      tuple([two, a]),
      tuple([one, b]),
      tuple([three, c]),
    ]);

    it("puts the results in front of the accumulator in reverse order, without the elements that don't match", () => {
      assert.deepStrictEqual(
        ets_match_spec_run_r(pairs, compilePairs(), Type.list([d])),
        Type.list([c, a, d]),
      );
    });

    it("gives the accumulator if no element matches", () => {
      const acc = Type.list([d]);
      const noMatches = Type.list([tuple([one, b]), tuple([two]), x]);

      assert.deepStrictEqual(
        ets_match_spec_run_r(noMatches, compilePairs(), acc),
        acc,
      );
    });

    it("gives the accumulator for an empty list", () => {
      for (const acc of [Type.list(), Type.list([d]), d]) {
        assert.deepStrictEqual(
          ets_match_spec_run_r(Type.list(), compilePairs(), acc),
          acc,
        );
      }
    });

    it("runs on elements that aren't tuples", () => {
      const terms = [
        a,
        one,
        Type.list([b]),
        Type.bitstring("c"),
        Type.map([[d, one]]),
      ];

      assert.deepStrictEqual(
        ets_match_spec_run_r(
          Type.list(terms),
          compile(var1, [], var1),
          Type.list(),
        ),
        Type.list([...terms].reverse()),
      );
    });

    it("keeps a result that is false", () => {
      const compiled = compile(var1, [], tuple([atom("is_atom"), var1]));

      assert.deepStrictEqual(
        ets_match_spec_run_r(Type.list([a, one]), compiled, Type.list()),
        Type.list([Type.boolean(false), Type.boolean(true)]),
      );
    });

    it("gives an improper list if the accumulator isn't a list", () => {
      assert.deepStrictEqual(
        ets_match_spec_run_r(pairs, compilePairs(), d),
        Type.improperList([c, a, d]),
      );
    });

    it("runs the same compiled match spec more than once", () => {
      const compiled = compilePairs();

      for (let i = 0; i < 2; ++i) {
        assert.deepStrictEqual(
          ets_match_spec_run_r(pairs, compiled, Type.list()),
          Type.list([c, a]),
        );
      }
    });

    it("runs a copy of a compiled match spec", () => {
      const compiled = compilePairs();

      const copy = Erlang["binary_to_term/1"](
        Erlang["term_to_binary/1"](compiled),
      );

      assert.deepStrictEqual(
        ets_match_spec_run_r(pairs, copy, Type.list()),
        Type.list([c, a]),
      );
    });

    it("raises ArgumentError if the first argument is not a proper list", () => {
      const improperList = Type.improperList([tuple([two, a]), x]);

      for (const list of [x, tuple([two, a]), improperList]) {
        assertBoxedError(
          () => ets_match_spec_run_r(list, compilePairs(), Type.list()),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("raises ArgumentError if the second argument is not a compiled match spec", () => {
      const spec = Type.list([tuple([var1, Type.list(), Type.list([var1])])]);

      for (const notCompiled of [
        Erlang["make_ref/0"](),
        spec,
        Type.list(),
        x,
      ]) {
        for (const list of [pairs, Type.list()]) {
          assertBoxedError(
            () => ets_match_spec_run_r(list, notCompiled, Type.list()),
            "ArgumentError",
            "argument error",
          );
        }
      }
    });

    // Client-only: the test wraps the port the way a bundle registers it.
    it("is on top of the trace with its args when it raises", () => {
      // Wrapped the way a bundle registers it, so it pushes a frame of its own.
      const wrappedPort = Interpreter.defineErlangFunction(
        "ets",
        "match_spec_run_r",
        3,
        ets_match_spec_run_r,
        false,
      );

      const improperList = Type.improperList([tuple([two, a]), x]);
      const acc = Type.list([d]);

      for (const args of [
        [improperList, compilePairs(), acc],
        [pairs, Erlang["make_ref/0"](), acc],
      ]) {
        const error = raiseWithFrames(() => wrappedPort(...args));

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => [frame.module, frame.function]),
          [["ets", "match_spec_run_r"]],
        );

        assert.deepStrictEqual(
          error.stacktrace[0].arityOrArgs,
          Type.list(args),
        );
      }
    });
  });

  describe("member/2", () => {
    it("tells whether the table has an object with the key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assertBoxedFalse(ets_member(table, a));

        ets_insert(
          table,
          Type.list([tuple([a, integer(1)]), tuple([a, integer(2)])]),
        );
        assertBoxedTrue(ets_member(table, a));
        assertBoxedFalse(ets_member(table, b));

        ets_delete_2(table, a);
        assertBoxedFalse(ets_member(table, a));
      }
    });

    it("keys that are equal but not strictly equal", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([integer(1)]));

        assertBoxedTrue(ets_member(table, integer(1)));

        assert.deepStrictEqual(
          ets_member(table, float(1.0)),
          Type.boolean(type === "ordered_set"),
        );
      }
    });

    it("key deleted from a fixed table", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([a]));
        ets_safe_fixtable(table, Type.boolean(true));
        ets_delete_2(table, a);

        assertBoxedFalse(ets_member(table, a));
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        assertBoxedTrue(ets_member(table, a));
      }
    });

    it("raises ArgumentError if the table can't be read", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_member(table, a),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("new/2", () => {
    it("returns a new reference for each unnamed table", () => {
      const table1 = newTable();
      const table2 = newTable();

      assert.isTrue(Type.isReference(table1));
      assert.isTrue(Type.isReference(table2));
      assert.notDeepEqual(table1, table2);
    });

    it("returns the name of a named table", () => {
      assert.strictEqual(newTable([namedTable]), tableName);
    });

    it("default options", () => {
      const settings = settingsOf([]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(settings.type, "set");
      assert.strictEqual(settings.protection, "protected");
      assert.strictEqual(settings.keypos, 1);
      assert.isNull(settings.heir);
      assert.isFalse(settings.isNamed);
      assert.strictEqual(settings.owner, ERTS.INIT_PID);
      assert.isFalse(settings.isCompressed);
      assert.isFalse(settings.hasReadConcurrency);
      assert.isFalse(settings.writeConcurrency);
      assert.isFalse(settings.hasDecentralizedCounters);
    });

    it("table types", () => {
      for (const type of ["bag", "duplicate_bag", "ordered_set", "set"]) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(settingsOf([atom(type)]).type, type);
      }
    });

    it("access modes", () => {
      for (const protection of ["private", "protected", "public"]) {
        assert.strictEqual(
          settingsOf([atom(protection)]).protection,
          protection,
        );
      }
    });

    it("keypos", () => {
      for (const keypos of [1, 2]) {
        const options = [tuple([atom("keypos"), integer(keypos)])];

        assert.strictEqual(settingsOf(options).keypos, keypos);
      }
    });

    it("keypos is cut to a signed 32-bit integer", () => {
      for (const [keypos, expected] of [
        [2147483647, 2147483647],
        [2147483648, -2147483648],
        [4294967295, -1],
        [4294967296, 0],
        [4294967297, 1],
        [4294967298, 2],
        [576460752303423487n, -1],
      ]) {
        const options = [tuple([atom("keypos"), integer(keypos)])];

        assert.strictEqual(settingsOf(options).keypos, expected);
      }
    });

    it("heir with data", () => {
      const {process} = runInProcess(() => null);
      const data = tuple([integer(1)]);

      assert.deepStrictEqual(
        settingsOf([tuple([atom("heir"), process.pid, data])]).heir,
        {pid: process.pid, data},
      );
    });

    it("heir without data", () => {
      const {process} = runInProcess(() => null);

      assert.deepStrictEqual(
        settingsOf([tuple([atom("heir"), process.pid])]).heir,
        {pid: process.pid, data: null},
      );
    });

    it("heir none", () => {
      assert.isNull(settingsOf([tuple([atom("heir"), atom("none")])]).heir);
    });

    it("heir that isn't alive is stored as none", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      for (const heir of [
        tuple([atom("heir"), process.pid]),
        tuple([atom("heir"), process.pid, integer(1)]),
      ]) {
        assert.isNull(settingsOf([heir]).heir);
      }
    });

    it("options that only tune speed and memory", () => {
      for (const option of [
        atom("compressed"),
        tuple([atom("decentralized_counters"), atom("false")]),
        tuple([atom("decentralized_counters"), atom("true")]),
        tuple([atom("read_concurrency"), atom("false")]),
        tuple([atom("read_concurrency"), atom("true")]),
        tuple([atom("write_concurrency"), atom("auto")]),
        tuple([atom("write_concurrency"), atom("false")]),
        tuple([atom("write_concurrency"), atom("true")]),
        fixedLocks(integer(1)),
        fixedLocks(integer(3)),
        fixedLocks(integer(32768)),
      ]) {
        assert.isTrue(Type.isReference(newTable([option])));
      }
    });

    it("compressed", () => {
      for (const protection of ["private", "protected", "public"]) {
        const options = [atom("compressed"), atom(protection)];

        assert.isTrue(settingsOf(options).isCompressed);
      }
    });

    it("read_concurrency", () => {
      const off = pair("read_concurrency", "false");
      const on = pair("read_concurrency", "true");

      for (const [options, expected] of [
        [[off], false],
        [[on], true],
        [[on, off], false],
        [[off, on], true],
        [[atom("ordered_set"), on], true],
        [[atom("public"), on], true],
        [[atom("private"), on], false],
        [[on, atom("private")], false],
      ]) {
        assert.strictEqual(settingsOf(options).hasReadConcurrency, expected);
      }
    });

    it("write_concurrency", () => {
      const auto = pair("write_concurrency", "auto");
      const locks = fixedLocks(integer(128));
      const off = pair("write_concurrency", "false");
      const on = pair("write_concurrency", "true");

      for (const [options, expected] of [
        [[off], false],
        [[on], true],
        [[auto], "auto"],
        [[locks], 128],
        [[on, off], false],
        [[auto, off], false],
        [[locks, off], false],
        [[auto, on], true],
        [[locks, on], true],
        [[on, auto], "auto"],
        [[locks, auto], "auto"],
        [[on, locks], 128],
        [[atom("ordered_set"), on], true],
        [[atom("ordered_set"), auto], "auto"],
        [[atom("public"), on], true],
        [[atom("private"), on], false],
        [[atom("private"), auto], false],
        [[atom("private"), locks], false],
        [[on, atom("private")], false],
        [[atom("ordered_set"), atom("private"), on], false],
      ]) {
        assert.strictEqual(settingsOf(options).writeConcurrency, expected);
      }
    });

    it("a fixed number of locks is rounded down to a power of two, at least 64", () => {
      for (const [count, expected] of [
        [1, 64],
        [63, 64],
        [64, 64],
        [127, 64],
        [128, 128],
        [1000, 512],
        [32767, 16384],
        [32768, 32768],
      ]) {
        assert.strictEqual(
          settingsOf([fixedLocks(integer(count))]).writeConcurrency,
          expected,
        );
      }
    });

    it("decentralized_counters", () => {
      const auto = pair("write_concurrency", "auto");
      const countersOff = pair("decentralized_counters", "false");
      const countersOn = pair("decentralized_counters", "true");
      const locks = fixedLocks(integer(64));
      const off = pair("write_concurrency", "false");
      const on = pair("write_concurrency", "true");
      const orderedSet = atom("ordered_set");
      const privateMode = atom("private");

      for (const [options, expected] of [
        // Without the option, the type and write_concurrency decide.
        [[on], false],
        [[auto], true],
        [[locks], true],
        [[auto, on], false],
        [[locks, on], false],
        [[on, auto], true],
        [[auto, off], false],
        [[auto, off, on], false],
        [[orderedSet], false],
        [[orderedSet, on], true],
        [[on, orderedSet], true],
        [[orderedSet, auto], true],

        // The type at the point of the write_concurrency option counts.
        [[orderedSet, on, atom("bag")], true],
        [[orderedSet, atom("bag"), on], false],

        // The option wins, wherever it is.
        [[countersOn, on], true],
        [[on, countersOn], true],
        [[countersOff, auto], false],
        [[auto, countersOff], false],
        [[countersOff, orderedSet, on], false],
        [[on, countersOff, countersOn], true],
        [[on, countersOn, countersOff], false],

        // They are off without write concurrency.
        [[countersOn], false],
        [[countersOn, off], false],
        [[orderedSet, countersOn], false],
        [[privateMode, auto], false],
        [[privateMode, on, countersOn], false],
        [[orderedSet, on, privateMode], false],
      ]) {
        assert.strictEqual(
          settingsOf(options).hasDecentralizedCounters,
          expected,
        );
      }
    });

    it("the last option of each kind wins", () => {
      const settings = settingsOf([
        atom("bag"),
        atom("public"),
        tuple([atom("keypos"), integer(3)]),
        tuple([atom("heir"), ERTS.INIT_PID, integer(1)]),
        atom("ordered_set"),
        atom("private"),
        tuple([atom("keypos"), integer(2)]),
        tuple([atom("heir"), atom("none")]),
      ]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(settings.type, "ordered_set");
      assert.strictEqual(settings.protection, "private");
      assert.strictEqual(settings.keypos, 2);
      assert.isNull(settings.heir);
    });

    it("the default type and access mode don't undo an earlier option", () => {
      for (const type of ["bag", "duplicate_bag", "ordered_set"]) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(settingsOf([atom(type), atom("set")]).type, type);
      }

      for (const protection of ["private", "public"]) {
        assert.strictEqual(
          settingsOf([atom(protection), atom("protected")]).protection,
          protection,
        );
      }
    });

    it("a fixed number of locks is for tables that aren't an ordered set", () => {
      const locks = fixedLocks(integer(64));

      for (const type of ["bag", "duplicate_bag", "set"]) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.strictEqual(settingsOf([atom(type), locks]).type, type);
      }

      // Only the last option of each kind counts.

      const settings1 = settingsOf([atom("ordered_set"), locks, atom("bag")]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(settings1.type, "bag");

      const settings2 = settingsOf([
        atom("ordered_set"),
        locks,
        tuple([atom("write_concurrency"), atom("false")]),
      ]);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(settings2.type, "ordered_set");
    });

    it("raises ArgumentError if an ordered set has a fixed number of locks", () => {
      const locks = fixedLocks(integer(64));
      const orderedSet = atom("ordered_set");

      for (const options of [
        [orderedSet, locks],
        [locks, orderedSet],
        [orderedSet, locks, atom("set")],
        [orderedSet, locks, atom("private")],
      ]) {
        assertBoxedError(
          () => newTable(options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid options"),
        );
      }
    });

    it("raises ArgumentError if the name is taken", () => {
      newTable([namedTable]);

      assertBoxedError(
        () => newTable([namedTable]),
        "ArgumentError",
        buildArgumentErrorMsg(1, "table name already exists"),
      );
    });

    it("raises ArgumentError if an option is invalid, also when the name is taken", () => {
      newTable([namedTable]);

      assertBoxedError(
        () => newTable([namedTable, atom("abc")]),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    });

    it("raises ArgumentError if the name isn't an atom", () => {
      assertBoxedError(
        () => ets_new(Type.bitstring("my_table"), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError if the options aren't a list", () => {
      assertBoxedError(
        () => ets_new(tableName, atom("set")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a list"),
      );
    });

    it("raises ArgumentError if the options are an improper list", () => {
      assertBoxedError(
        () => ets_new(tableName, Type.improperList([atom("set"), atom("bag")])),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a proper list"),
      );
    });

    it("raises ArgumentError if both arguments are invalid", () => {
      assertBoxedError(
        () => ets_new(integer(1), atom("set")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not a list"],
        ]),
      );
    });

    it("raises ArgumentError if an option is invalid", () => {
      const reference = ERTS.uniqueReference();
      const remotePid = Type.pid("x", [1, 0, 1]);

      for (const option of [
        atom("abc"),
        atom("nil"),
        integer(1),
        Type.bitstring("set"),
        Type.list([atom("set")]),
        tuple([]),
        tuple([atom("keypos")]),
        tuple([integer(1), integer(2)]),
        tuple([atom("abc"), atom("true")]),
        tuple([atom("compressed"), atom("true")]),
        tuple([namedTable, atom("true")]),
        tuple([atom("set"), atom("true")]),
        tuple([atom("keypos"), integer(-1)]),
        tuple([atom("keypos"), integer(0)]),
        tuple([atom("keypos"), integer(576460752303423488n)]),
        tuple([atom("keypos"), Type.float(1.0)]),
        tuple([atom("keypos"), integer(1), integer(2)]),
        tuple([atom("heir"), atom("abc")]),
        tuple([atom("heir"), reference]),
        tuple([atom("heir"), remotePid]),
        tuple([atom("heir"), atom("none"), integer(1)]),
        tuple([atom("heir"), reference, integer(1)]),
        tuple([atom("heir"), remotePid, integer(1)]),
        tuple([atom("heir"), ERTS.INIT_PID, integer(1), integer(2)]),
        tuple([atom("decentralized_counters"), atom("auto")]),
        tuple([atom("read_concurrency"), atom("auto")]),
        tuple([atom("write_concurrency"), atom("abc")]),
        tuple([atom("write_concurrency"), integer(1)]),
        tuple([atom("write_concurrency"), tuple([])]),
        tuple([
          atom("write_concurrency"),
          tuple([atom("debug_hash_fixed_number_of_locks")]),
        ]),
        tuple([atom("write_concurrency"), tuple([atom("abc"), integer(64)])]),
        fixedLocks(integer(-1)),
        fixedLocks(integer(0)),
        fixedLocks(integer(32769)),
        fixedLocks(integer(18446744073709551680n)),
        fixedLocks(Type.float(64.0)),
        fixedLocks(atom("abc")),
      ]) {
        assertBoxedError(
          () => newTable([option]),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid options"),
        );
      }
    });
  });

  describe("next/2, next_lookup/2, prev/2 and prev_lookup/2", () => {
    const FUNCTIONS = [
      {name: "next", startName: "first"},
      {name: "next_lookup", startName: "first_lookup"},
      {name: "prev", startName: "last"},
      {name: "prev_lookup", startName: "last_lookup"},
    ];

    const isLookup = (name) => name.endsWith("_lookup");
    const step = (name, table, key) => Erlang_Ets[`${name}/2`](table, key);

    // What the function returns for a step to the given key.
    function stepResult(name, key, objects = [tuple([key])]) {
      return isLookup(name) ? tuple([key, Type.list(objects)]) : key;
    }

    // The results of a whole walk, the one of the starting function included.
    function walk({name, startName}, table) {
      const results = [];
      let result = Erlang_Ets[`${startName}/1`](table);

      while (!Interpreter.isStrictlyEqual(result, endOfTable)) {
        results.push(result);
        // No table here has more keys, so a walk that never ends fails instead of hanging.
        assert.isAtMost(results.length, 100);

        const key = isLookup(name) ? Type.tupleGet(result, 0) : result;
        result = step(name, table, key);
      }

      return results;
    }

    it("a whole walk gives every key once", () => {
      const keys = Array.from({length: 100}, (_item, i) => integer(i));
      const objects = keys.map((key) => tuple([a, key]));

      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, Type.list(objects));

        for (const fun of FUNCTIONS) {
          const results = walk(fun, table);
          const expected = keys.map((key, i) =>
            stepResult(fun.name, key, [objects[i]]),
          );

          if (type !== "ordered_set") {
            assert.sameDeepMembers(results, expected);
          } else if (fun.startName.startsWith("last")) {
            assert.deepStrictEqual(results, expected.reverse());
          } else {
            assert.deepStrictEqual(results, expected);
          }
        }
      }
    });

    it("several objects with a key", () => {
      const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([tuple([b]), ...objects]));

        for (const fun of FUNCTIONS) {
          assert.sameDeepMembers(walk(fun, table), [
            stepResult(fun.name, a, objects),
            stepResult(fun.name, b),
          ]);
        }
      }
    });

    it("missing key in an ordered set", () => {
      const table = newTable([atom("ordered_set")]);
      const emptyTable = newTable([atom("ordered_set")]);
      ets_insert(table, Type.list([tuple([integer(1)]), tuple([integer(3)])]));

      for (const {name} of FUNCTIONS) {
        const isNext = name.startsWith("next");
        const one = stepResult(name, integer(1));
        const three = stepResult(name, integer(3));

        for (const [key, expected] of [
          [integer(0), isNext ? one : endOfTable],
          [integer(2), isNext ? three : one],
          [a, isNext ? endOfTable : three],
        ]) {
          assert.deepStrictEqual(step(name, table, key), expected);
          assert.deepStrictEqual(step(name, emptyTable, key), endOfTable);
        }
      }
    });

    it("1.0 as the key in an ordered set with 1", () => {
      const table = newTable([atom("ordered_set")]);
      const keys = [integer(0), integer(1), integer(2)];
      ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      for (const {name} of FUNCTIONS) {
        assert.deepStrictEqual(
          step(name, table, float(1.0)),
          stepResult(name, integer(name.startsWith("next") ? 2 : 0)),
        );
      }
    });

    it(":$end_of_table as a stored key in a table that isn't an ordered set", () => {
      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([endOfTable]));

        for (const {name} of FUNCTIONS) {
          assert.deepStrictEqual(step(name, table, endOfTable), endOfTable);
        }
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() => {
          const newTableId = newTable([atom(protection)]);
          ets_insert(newTableId, tuple([a]));

          return newTableId;
        });

        for (const {name} of FUNCTIONS) {
          assert.deepStrictEqual(step(name, table, a), endOfTable);
        }
      }
    });

    it("raises ArgumentError if the table doesn't take the key", () => {
      const cases = [[atom("ordered_set"), endOfTable]];

      for (const type of ["bag", "duplicate_bag", "set"]) {
        for (const key of [a, float(1.0), endOfTable]) {
          cases.push([atom(type), key]);
        }
      }

      for (const [type, key] of cases) {
        const table = newTable([type]);
        ets_insert(table, tuple([integer(1)]));

        for (const {name} of FUNCTIONS) {
          assertBoxedError(
            () => step(name, table, key),
            "ArgumentError",
            buildArgumentErrorMsg(2, "not a key that exists in the table"),
          );
        }
      }
    });

    // The key is missing too, but only the table is reported.
    it("raises ArgumentError if the table can't be read", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        for (const {name} of FUNCTIONS) {
          assertBoxedError(
            () => step(name, table, a),
            "ArgumentError",
            buildArgumentErrorMsg(1, message),
          );
        }
      }
    });
  });

  describe("rename/2", () => {
    const object = tuple([a, integer(1)]);

    it("named table", () => {
      newTable([namedTable]);
      ets_insert(tableName, object);
      const reference = ets_whereis(tableName);

      assert.strictEqual(ets_rename(tableName, newName), newName);

      assert.deepStrictEqual(ets_lookup(newName, a), Type.list([object]));
      assert.deepStrictEqual(ets_whereis(newName), reference);

      // The old name is free again.
      assert.deepStrictEqual(ets_whereis(tableName), atom("undefined"));
      assert.strictEqual(newTable([namedTable]), tableName);
    });

    it("named table by its reference", () => {
      newTable([namedTable]);
      const reference = ets_whereis(tableName);

      assert.strictEqual(ets_rename(reference, newName), newName);
      assert.deepStrictEqual(ets_whereis(newName), reference);
    });

    it("named table back to its old name", () => {
      newTable([namedTable]);
      ets_rename(tableName, newName);

      assert.strictEqual(ets_rename(newName, tableName), tableName);
      assert.deepStrictEqual(ets_whereis(newName), atom("undefined"));
    });

    it("the new name is free after the table is deleted", () => {
      newTable([namedTable]);
      ets_rename(tableName, newName);
      ets_delete_1(newName);

      assert.deepStrictEqual(ets_whereis(newName), atom("undefined"));
    });

    it("unnamed table, also to its own name and to a taken one", () => {
      const table = newTable();
      ets_insert(table, object);

      assert.deepStrictEqual(ets_rename(table, newName), table);
      assert.deepStrictEqual(ets_whereis(newName), atom("undefined"));
      assert.deepStrictEqual(ets_rename(table, newName), table);

      newTable([namedTable]);
      const reference = ets_whereis(tableName);

      assert.deepStrictEqual(ets_rename(table, tableName), table);
      assert.deepStrictEqual(ets_whereis(tableName), reference);
      assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
    });

    it("public table of another process", () => {
      runInProcess(() => newTable([namedTable, atom("public")]));

      assert.strictEqual(ets_rename(tableName, newName), newName);
    });

    it("raises ArgumentError if the name is taken, also by the table itself", () => {
      newTable([namedTable]);
      ets_new(newName, Type.list([namedTable]));

      for (const name of [newName, tableName]) {
        const reference = ets_whereis(name);

        assertBoxedError(
          () => ets_rename(tableName, name),
          "ArgumentError",
          buildArgumentErrorMsg(2, "table name already exists"),
        );

        assert.deepStrictEqual(ets_whereis(name), reference);
      }
    });

    it("raises ArgumentError if the name isn't an atom", () => {
      for (const table of [newTable(), newTable([namedTable])]) {
        assertBoxedError(
          () => ets_rename(table, integer(1)),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid table name (must be an atom)"),
        );
      }
    });

    it("raises ArgumentError if both arguments are invalid", () => {
      assertBoxedError(
        () => ets_rename(tableName, integer(1)),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "the table identifier does not refer to an existing ETS table"],
          [2, "invalid table name (must be an atom)"],
        ]),
      );
    });

    it("raises ArgumentError if the table of another process isn't public", () => {
      for (const protection of ["protected", "private"]) {
        const {result: table} = runInProcess(() =>
          newTable([atom(protection)]),
        );

        assertBoxedError(
          () => ets_rename(table, newName),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier refers to an ETS table with insufficient access rights",
          ),
        );
      }
    });

    it("raises ArgumentError if there's no such table", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      for (const [table, message] of [
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_rename(table, newName),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("safe_fixtable/2", () => {
    // A public table with the object {:a}.
    function newFilledTable(type) {
      const table = newTable([atom(type), atom("public")]);
      ets_insert(table, tuple([a]));

      return table;
    }

    function assertNoPlace(table) {
      assertBoxedError(
        () => ets_next(table, a),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a key that exists in the table"),
      );
    }

    it("a walk goes on from each key it deletes", () => {
      const keys = Array.from({length: 100}, (_item, i) => integer(i));

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(
          table,
          Type.list(keys.flatMap((key) => [tuple([key, a]), tuple([key, b])])),
        );

        assert.deepStrictEqual(ets_safe_fixtable(table, isTrue), isTrue);

        const walked = [];
        let key = ets_first(table);

        while (!Interpreter.isStrictlyEqual(key, endOfTable)) {
          walked.push(key);
          ets_delete_2(table, key);

          assert.deepStrictEqual(ets_lookup(table, key), Type.list());
          assert.deepStrictEqual(ets_first(table), ets_next(table, key));

          key = ets_next(table, key);
        }

        assert.sameDeepMembers(walked, keys);
        assert.deepStrictEqual(ets_safe_fixtable(table, isFalse), isTrue);
      }
    });

    it("a deleted key put back", () => {
      for (const type of TABLE_TYPES) {
        const table = newFilledTable(type);
        ets_safe_fixtable(table, isTrue);
        ets_delete_2(table, a);
        ets_insert(table, tuple([a, b]));

        assert.deepStrictEqual(ets_first(table), a);
        assert.deepStrictEqual(ets_next(table, a), endOfTable);
        assert.deepStrictEqual(
          ets_lookup(table, a),
          Type.list([tuple([a, b])]),
        );
      }
    });

    it("only a key deleted while the table is fixed keeps its place", () => {
      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newFilledTable(type);
        ets_delete_2(table, a);
        ets_safe_fixtable(table, isTrue);
        ets_safe_fixtable(table, isTrue);
        ets_delete_2(table, a);
        assertNoPlace(table);

        ets_insert(table, tuple([a]));
        ets_delete_2(table, a);

        ets_safe_fixtable(table, isFalse);

        for (const name of ["next", "next_lookup", "prev", "prev_lookup"]) {
          assert.deepStrictEqual(Erlang_Ets[`${name}/2`](table, a), endOfTable);
        }

        ets_safe_fixtable(table, isFalse);
        assertNoPlace(table);
      }
    });

    it("unfixing by a process that has no fixation does nothing", () => {
      const table = newFilledTable("set");
      assert.deepStrictEqual(ets_safe_fixtable(table, isFalse), isTrue);

      ets_safe_fixtable(table, isTrue);
      ets_delete_2(table, a);

      const {result} = runInProcess(() => ets_safe_fixtable(table, isFalse));

      assert.deepStrictEqual(result, isTrue);
      assert.deepStrictEqual(ets_next(table, a), endOfTable);
    });

    it("a process that ends lets go of the table", () => {
      const table = newFilledTable("set");

      const {process} = runInProcess(() => {
        ets_safe_fixtable(table, isTrue);
        ets_safe_fixtable(table, isTrue);
      });

      ets_delete_2(table, a);
      assert.deepStrictEqual(ets_next(table, a), endOfTable);

      process.next = () => Scheduler.state.stack.pop();
      Scheduler.resume(process);
      Scheduler.run();

      assertNoPlace(table);
    });

    it("the table keeps the times it was first fixed", () => {
      const toBigInt = Type.integerToBigInt;

      // The timestamp as a number of microseconds.
      const microseconds = (timestamp) => {
        const [megaSecs, secs, microSecs] = Type.tupleToArray(timestamp).map(
          (part) => toBigInt(part),
        );

        return (megaSecs * 1_000_000n + secs) * 1_000_000n + microSecs;
      };

      const table = newFilledTable("set");

      const monotonicBefore = Erlang["monotonic_time/0"]();
      const timestampBefore = Erlang["timestamp/0"]();
      ets_safe_fixtable(table, isTrue);
      const timestampAfter = Erlang["timestamp/0"]();
      const monotonicAfter = Erlang["monotonic_time/0"]();

      const {fixedAt} = ERTS.etsTables.find(table, "read");
      const {monotonic, timestamp} = fixedAt;

      assert.isTrue(Type.isInteger(monotonic));
      assert.isTrue(toBigInt(monotonic) >= toBigInt(monotonicBefore));
      assert.isTrue(toBigInt(monotonic) <= toBigInt(monotonicAfter));

      assert.isTrue(microseconds(timestamp) >= microseconds(timestampBefore));
      assert.isTrue(microseconds(timestamp) <= microseconds(timestampAfter));

      runInProcess(() => ets_safe_fixtable(table, isTrue));
      ets_safe_fixtable(table, isFalse);

      assert.strictEqual(ERTS.etsTables.find(table, "read").fixedAt, fixedAt);
    });

    it("raises ArgumentError if the second argument isn't a boolean", () => {
      for (const arg of [a, integer(1), atom("nil")]) {
        assertBoxedError(
          () => ets_safe_fixtable(newTable(), arg),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a boolean value"),
        );
      }
    });

    // The second argument is wrong too, but only the table is reported.
    it("raises ArgumentError if the table can't be read", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_safe_fixtable(table, integer(1)),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("select/1", () => {
    const any = atom("_");
    const c = atom("c");
    const k = atom("k");
    const one = integer(1);
    const two = integer(2);
    const three = integer(3);
    const var1 = atom("$1");
    const zero = integer(0);

    const objects = [tuple([b, two]), tuple([c, three]), tuple([a, one])];
    const message = buildArgumentErrorMsg(1, "invalid continuation");

    const sort = (terms) => terms.toSorted(Interpreter.compareTerms);

    // The integers from 1 to the count, each given to the function.
    function numbered(count, fun) {
      return Array.from({length: count}, (_item, i) => fun(integer(i + 1)));
    }

    // The batches of a select with a limit, as arrays, given the result of its first call.
    function batches(result) {
      const all = [];

      while (result !== endOfTable) {
        const [batch, continuation] = result;

        all.push(Type.listToArray(batch));
        result = ets_select_1(continuation);
      }

      return all;
    }

    function chunkEvery(items, size) {
      const chunks = [];

      for (let i = 0; i < items.length; i += size) {
        chunks.push(items.slice(i, i + size));
      }

      return chunks;
    }

    const lengths = (arrays) => arrays.map((array) => array.length);

    // A match spec that gives $1 for the head.
    function numberSpec(head) {
      return Type.list([tuple([head, Type.list(), Type.list([var1])])]);
    }

    function withElement(continuation, index, term) {
      return tuple(continuation.with(index, term));
    }

    it("goes through the whole table", () => {
      const stored = numbered(7, (number) => tuple([number, a]));

      for (const type of TABLE_TYPES) {
        for (const limit of [1, 2, 3]) {
          const table = newTableWith(type, stored);

          const result = batches(
            ets_select_3(table, specFor([any]), integer(limit)),
          );

          const expected = chunkEvery(stored, limit);

          assert.deepStrictEqual(lengths(result), lengths(expected));
          assert.deepStrictEqual(sort(result.flat()), stored);

          if (type === "ordered_set") {
            assert.deepStrictEqual(result, expected);
          }
        }
      }
    });

    it("goes through a large table", () => {
      const stored = numbered(3000, (number) =>
        tuple([number, integer(number % 3)]),
      );

      const expected = stored.filter((object) => object[1] === zero);

      for (const type of TABLE_TYPES) {
        for (const limit of [1, 700]) {
          const table = newTableWith(type, stored);

          const result = batches(
            ets_select_3(table, specFor([tuple([any, zero])]), integer(limit)),
          );

          assert.deepStrictEqual(
            lengths(result),
            lengths(chunkEvery(expected, limit)),
          );

          assert.deepStrictEqual(sort(result.flat()), expected);
        }
      }
    });

    it("goes through several keys with several objects each", () => {
      const stored = [one, two, three].flatMap((key) =>
        numbered(4, (number) => tuple([key, number])),
      );

      const boundHeads = [one, two, three].map((key) => tuple([key, any]));

      for (const type of ["bag", "duplicate_bag"]) {
        for (const heads of [[any], boundHeads]) {
          for (const limit of [1, 2, 3, 4, 5]) {
            const table = newTableWith(type, stored);

            const result = batches(
              ets_select_3(table, specFor(heads), integer(limit)),
            );

            assert.deepStrictEqual(
              lengths(result),
              lengths(chunkEvery(stored, limit)),
            );

            assert.deepStrictEqual(sort(result.flat()), stored);
          }
        }
      }
    });

    it("the order of several objects with one key", () => {
      const stored = numbered(7, (number) => tuple([k, number]));

      for (const type of ["bag", "duplicate_bag"]) {
        for (const head of [tuple([any, var1]), tuple([k, var1])]) {
          for (const [limit, expected] of [
            [1, [[7], [6], [1], [5], [2], [4], [3]]],
            [2, [[6, 7], [4, 5], [2, 1], [3]]],
            [3, [[5, 6, 7], [2, 3, 4], [1]]],
            [7, [[1, 2, 3, 4, 5, 6, 7]]],
          ]) {
            const table = newTableWith(type, stored);

            assert.deepStrictEqual(
              batches(ets_select_3(table, numberSpec(head), integer(limit))),
              expected.map((batch) => batch.map((number) => integer(number))),
            );
          }
        }
      }
    });

    it("the next continuation of an ordered set", () => {
      const name = atom("hologram_ets_test_select_1");
      const nil = Type.list();
      const spec = specFor([a, b, c].map((key) => tuple([key, any])));

      ets_new(name, Type.list([atom("ordered_set"), namedTable]));
      ets_insert(name, Type.list(objects));

      // The table stays as it was given.
      for (const table of [name, ets_whereis(name)]) {
        const continuation1 = ets_select_3(table, spec, one)[1];
        const result2 = ets_select_1(continuation1);
        const result3 = ets_select_1(result2[1]);

        assertBatch(
          result2,
          [tuple([b, two])],
          [table, b, c, one, null, nil, zero, zero],
        );

        // A full batch has a continuation also at the end of the table.
        assertBatch(
          result3,
          [tuple([c, three])],
          [table, c, c, one, null, nil, zero, zero],
        );

        assert.strictEqual(result2[1][4], continuation1[4]);
        assert.strictEqual(ets_select_1(result3[1]), endOfTable);
      }
    });

    it("the next continuation of the other types", () => {
      const stored = numbered(5, (number) => tuple([k, number]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTableWith(type, stored);
        const spec = specFor([tuple([k, any])]);

        const continuation1 = ets_select_3(table, spec, two)[1];
        const result2 = ets_select_1(continuation1);

        assertBatch(result2, stored.slice(1, 3), [
          table,
          integer(-1),
          two,
          null,
          Type.list(stored.slice(0, 1)),
          one,
        ]);

        assert.strictEqual(result2[1][3], continuation1[3]);

        assert.deepStrictEqual(
          ets_select_1(result2[1]),
          tuple([Type.list(stored.slice(0, 1)), endOfTable]),
        );
      }
    });

    it("a continuation can be used again", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);
        const continuation = ets_select_3(table, specFor([any]), one)[1];

        assert.deepStrictEqual(
          ets_select_1(continuation),
          ets_select_1(continuation),
        );
      }
    });

    it("an ordered set that changes between the calls", () => {
      const insertKeys = (table, keys) =>
        ets_insert(table, Type.list(keys.map((key) => tuple([key]))));

      const assertNumbers = (batch, numbers) =>
        assert.deepStrictEqual(
          batch,
          Type.list(numbers.map((number) => integer(number))),
        );

      const table = newTable([atom("ordered_set")]);
      insertKeys(
        table,
        numbered(6, (number) => integer(2 * number)),
      );

      const [batch1, continuation1] = ets_select_3(
        table,
        numberSpec(tuple([var1])),
        two,
      );

      assertNumbers(batch1, [2, 4]);

      // The last key and the next one go, and there are new keys on both sides of the last one.
      ets_delete_2(table, integer(4));
      ets_delete_2(table, integer(6));
      insertKeys(table, [one, three, integer(5)]);

      const [batch2, continuation2] = ets_select_1(continuation1);
      assertNumbers(batch2, [5, 8]);

      // A key that is == to the last one isn't after it.
      ets_delete_2(table, integer(8));
      insertKeys(table, [float(8.0), integer(13)]);

      const [batch3, continuation3] = ets_select_1(continuation2);
      assertNumbers(batch3, [10, 12]);

      assert.deepStrictEqual(
        ets_select_1(continuation3),
        tuple([Type.list([integer(13)]), endOfTable]),
      );

      ets_internal_delete_all(table, atom("undefined"));
      assert.strictEqual(ets_select_1(continuation3), endOfTable);
    });

    it("keys given in part in an ordered set", () => {
      const item = atom("item");
      const user = atom("user");
      const zone = atom("zone");
      const keyed = (name, number) => tuple([tuple([name, number]), a]);

      const table = newTableWith("ordered_set", [
        keyed(item, one),
        ...numbered(5, (number) => keyed(user, number)),
        keyed(zone, one),
      ]);

      const spec = numberSpec(tuple([tuple([user, var1]), any]));
      const users = numbered(5, (number) => number);

      for (const limit of [1, 2, 5]) {
        assert.deepStrictEqual(
          batches(ets_select_3(table, spec, integer(limit))),
          chunkEvery(users, limit),
        );
      }

      const twoHeads = Type.list(
        [zone, item].map((name) =>
          tuple([
            tuple([tuple([name, any]), any]),
            Type.list(),
            Type.list([name]),
          ]),
        ),
      );

      assert.deepStrictEqual(batches(ets_select_3(table, twoHeads, one)), [
        [item],
        [zone],
      ]);
    });

    it("the end of the table", () => {
      assert.strictEqual(ets_select_1(endOfTable), endOfTable);
    });

    it("raises ArgumentError if the table can't be read", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);
        const continuation = ets_select_3(table, specFor([any]), one)[1];

        const {result: privateTable} = runInProcess(() =>
          newTable([atom(type), atom("private")]),
        );

        for (const tableId of [
          privateTable,
          tableName,
          ERTS.uniqueReference(),
          one,
        ]) {
          assertBoxedError(
            () => ets_select_1(withElement(continuation, 0, tableId)),
            "ArgumentError",
            message,
          );
        }

        ets_delete_1(table);

        assertBoxedError(
          () => ets_select_1(continuation),
          "ArgumentError",
          message,
        );
      }
    });

    it("raises ArgumentError for a term that isn't a continuation", () => {
      for (const term of [
        a,
        one,
        Type.list(),
        Type.bitstring("abc"),
        ERTS.uniqueReference(),
        tuple([]),
        tuple([a]),
        tuple([newTable()]),
      ]) {
        assertBoxedError(() => ets_select_1(term), "ArgumentError", message);
      }
    });

    it("raises ArgumentError if the match spec isn't a live compiled one", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);
        const specIndex = type === "ordered_set" ? 4 : 3;
        const continuation = ets_select_3(table, specFor([any]), one)[1];

        for (const spec of [ERTS.uniqueReference(), specFor([any]), a]) {
          assertBoxedError(
            () => ets_select_1(withElement(continuation, specIndex, spec)),
            "ArgumentError",
            message,
          );
        }
      }
    });

    // Client-only: the test counts what the port reads from the client's table.
    it("reads only the slots it needs", () => {
      const table = newTableWith(
        "set",
        numbered(2000, (number) => tuple([number])),
      );

      const etsTable = ERTS.etsTables.find(table, "read");
      const slotSize = etsTable.slot(0).length;
      const slotIndexes = [];

      etsTable.slot = (index) => {
        slotIndexes.push(index);
        return EtsTable.prototype.slot.call(etsTable, index);
      };

      let result = ets_select_3(table, specFor([any]), one);

      // The rest of the first slot is given before the next slot is read.
      for (let i = 1; i < slotSize; ++i) {
        result = ets_select_1(result[1]);
      }

      assert.deepStrictEqual(slotIndexes, [0]);

      ets_select_1(result[1]);
      assert.deepStrictEqual(slotIndexes, [0, 1]);
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace(
        "ets",
        Erlang_Ets,
        "select",
        [a],
        "_select_continue",
        2,
      );
    });
  });

  describe("select/1 with a hand-made continuation of an ordered set", () => {
    const [x, y] = ["x", "y"].map((name) => atom(name));
    const maxSmall = 2n ** 59n - 1n;
    const message = buildArgumentErrorMsg(1, "invalid continuation");
    const minSmall = -(2n ** 59n);
    const nil = Type.list();
    const var1 = atom("$1");

    // Checks a long batch and what comes after it. The items are compared as an array, since a long
    // list is too deep to compare.
    function assertLongBatch(result, items, next) {
      assert.deepStrictEqual(Type.listToArray(result[0]), items);
      assert.deepStrictEqual(result[1], next);
    }

    // The integers from the first to the last, in either direction.
    function range(first, last) {
      const step = first <= last ? 1 : -1;

      return Array.from({length: Math.abs(last - first) + 1}, (_item, i) =>
        integer(first + i * step),
      );
    }

    // A compiled match spec that gives the first element of the objects.
    function numberSpec() {
      return ets_match_spec_compile(
        Type.list([tuple([tuple([var1]), nil, Type.list([var1])])]),
      );
    }

    // An ordered set with the keys from 1 to the count.
    function numberedTable(count) {
      return newTableWith(
        "ordered_set",
        range(1, count).map((number) => tuple([number])),
      );
    }

    // A continuation that goes on after the key, or before it for a reverse one, with the given
    // elements changed.
    function orderedContinuation(table, lastKey, limit, changes = {}) {
      const {
        accum = nil,
        end = nil,
        got = 0,
        reverse = 0,
        spec = numberSpec(),
      } = changes;

      return tuple([
        table,
        lastKey,
        end,
        integer(limit),
        spec,
        accum,
        integer(reverse),
        integer(got),
      ]);
    }

    // The same continuation with other elements, given as [index, term] pairs.
    function withElements(continuation, elements) {
      return elements.reduce(
        (result, [index, term]) => tuple(result.with(index, term)),
        continuation,
      );
    }

    it("goes on after the last key", () => {
      const table = numberedTable(6);
      const spec = numberSpec();

      for (const [lastKey, batch, nextKey] of [
        [integer(2), range(3, 4), integer(4)],
        [float(2.5), range(3, 4), integer(4)],
        [float(2.0), range(3, 4), integer(4)],
        [integer(-1), range(1, 2), integer(2)],
      ]) {
        // The end isn't looked at in a walk this short, and it's carried over.
        for (const end of [
          nil,
          integer(3),
          integer(1),
          a,
          tuple([integer(1), atom("_")]),
        ]) {
          const continuation = orderedContinuation(table, lastKey, 2, {
            end,
            spec,
          });

          assert.deepStrictEqual(
            ets_select_1(continuation),
            tuple([
              Type.list(batch),
              withElements(continuation, [[1, nextKey]]),
            ]),
          );
        }
      }

      assert.deepStrictEqual(
        ets_select_1(orderedContinuation(table, integer(5), 2)),
        tuple([Type.list([integer(6)]), endOfTable]),
      );

      for (const lastKey of [integer(6), a]) {
        assert.strictEqual(
          ets_select_1(orderedContinuation(table, lastKey, 2)),
          endOfTable,
        );
      }
    });

    it("goes on before the last key in reverse", () => {
      const table = numberedTable(6);
      const spec = numberSpec();

      // Any integer but 0 is for the reverse, and it's carried over.
      for (const reverse of [1, 2, -1, maxSmall, minSmall]) {
        for (const [lastKey, batch, nextKey] of [
          [integer(4), range(3, 2), integer(2)],
          [float(3.5), range(3, 2), integer(2)],
          [float(4.0), range(3, 2), integer(2)],
          [a, range(6, 5), integer(5)],
        ]) {
          for (const end of [nil, integer(3), integer(5)]) {
            const continuation = orderedContinuation(table, lastKey, 2, {
              end,
              reverse,
              spec,
            });

            assert.deepStrictEqual(
              ets_select_1(continuation),
              tuple([
                Type.list(batch),
                withElements(continuation, [[1, nextKey]]),
              ]),
            );
          }
        }
      }

      assert.deepStrictEqual(
        ets_select_1(orderedContinuation(table, integer(2), 2, {reverse: 1})),
        tuple([Type.list([integer(1)]), endOfTable]),
      );

      assert.strictEqual(
        ets_select_1(orderedContinuation(table, integer(1), 2, {reverse: 1})),
        endOfTable,
      );
    });

    it("goes the other way to the end of the table with the limit 0", () => {
      const table = numberedTable(6);
      const improper = Type.improperList([x, y]);
      const threeNumbers = range(1, 3);

      for (const [lastKey, changes, expected] of [
        [2, {}, Type.list(range(1, 1))],
        [4, {}, Type.list(threeNumbers)],
        [1, {}, nil],
        [2, {reverse: 1}, Type.list(range(6, 3))],
        [2, {reverse: -1}, Type.list(range(6, 3))],
        [6, {reverse: 1}, nil],
        [4, {end: integer(2)}, Type.list(threeNumbers)],
        [
          4,
          {accum: Type.list([x, y]), got: 2},
          Type.list([...threeNumbers, x, y]),
        ],
        [4, {got: -3}, Type.list(threeNumbers)],
        [1, {accum: Type.list([x]), got: 1}, Type.list([x])],
        [1, {accum: improper, got: 1}, improper],
        [
          4,
          {accum: improper, got: 1},
          Type.improperList([...threeNumbers, x, y]),
        ],
      ]) {
        assert.deepStrictEqual(
          ets_select_1(
            orderedContinuation(table, integer(lastKey), 0, changes),
          ),
          expected,
        );
      }
    });

    it("goes on with the results and the count it's given", () => {
      const table = numberedTable(6);

      for (const [limit, changes, batch, lastKey] of [
        [2, {accum: Type.list([x]), got: 1}, [x, ...range(3, 3)], 3],
        [3, {accum: Type.list([x])}, [x, ...range(3, 5)], 5],
        [3, {got: 1}, range(3, 4), 4],
        [2, {got: -1}, range(3, 5), 5],
        // The count never equals the limit, so nothing stops the walk.
        [2, {accum: Type.list([x, y]), got: 2}, [y, x, ...range(3, 6)], 6],
        [2, {got: maxSmall - 10n}, range(3, 6), 6],
        [-1, {}, range(3, 6), 6],
        [minSmall, {}, range(3, 6), 6],
        // A count under a negative limit can still reach it.
        [-1, {got: -3}, range(3, 4), 4],
      ]) {
        const continuation = orderedContinuation(
          table,
          integer(2),
          limit,
          changes,
        );

        assert.deepStrictEqual(
          ets_select_1(continuation),
          tuple([
            Type.list(batch),
            withElements(continuation, [
              [1, integer(lastKey)],
              [5, nil],
              [7, integer(0)],
            ]),
          ]),
        );
      }
    });

    it("counts exactly when both the limit and the count are big", () => {
      const table = numberedTable(5);

      // Above 2^53 a JS number can't tell all of these integers apart.
      for (const [limit, got, lastKey] of [
        [maxSmall, maxSmall - 3n, 3],
        [2n ** 53n + 2n, 2n ** 53n, 2],
        [minSmall + 3n, minSmall, 3],
        // The count is at the limit already, so nothing stops the walk.
        [maxSmall, maxSmall, 5],
      ]) {
        const continuation = orderedContinuation(table, integer(0), limit, {
          got,
        });

        assert.deepStrictEqual(
          ets_select_1(continuation),
          tuple([
            Type.list(range(1, lastKey)),
            withElements(continuation, [
              [1, integer(lastKey)],
              [7, integer(0)],
            ]),
          ]),
        );
      }
    });

    it("nothing is left with the results and the count it's given", () => {
      const table = numberedTable(6);
      const lastBatch = (items) => tuple([Type.list(items), endOfTable]);

      for (const [limit, changes, expected] of [
        [2, {accum: Type.list([x]), got: 1}, lastBatch([x])],
        [2, {accum: Type.list([x, y]), got: 2}, lastBatch([y, x])],
        [2, {got: 1}, lastBatch([])],
        [2, {got: -1}, lastBatch([])],
        [-1, {}, endOfTable],
        // The results are lost when the count is 0.
        [2, {accum: Type.list([x])}, endOfTable],
        [2, {accum: Type.improperList([x, y])}, endOfTable],
      ]) {
        assert.deepStrictEqual(
          ets_select_1(orderedContinuation(table, integer(6), limit, changes)),
          expected,
        );
      }
    });

    it("looks at the end only after each 1,000 objects", () => {
      const table = numberedTable(3000);

      for (const [lastKey, limit, end, reverse, first, last] of [
        [500, 5000, integer(1000), 0, 501, 1500],
        [500, 5000, integer(1499), 0, 501, 1500],
        [500, 5000, integer(1500), 0, 501, 2500],
        [500, 5000, integer(1501), 0, 501, 2500],
        [500, 5000, integer(2499), 0, 501, 2500],
        [500, 5000, integer(2500), 0, 501, 3000],
        [500, 5000, nil, 0, 501, 3000],
        [500, -1, integer(1000), 0, 501, 1500],
        [2500, 5000, integer(2000), 1, 2499, 1500],
        [2500, 5000, integer(1501), 1, 2499, 1500],
        [2500, 5000, integer(1500), 1, 2499, 500],
        [2500, 5000, integer(501), 1, 2499, 500],
        [2500, 5000, integer(500), 1, 2499, 1],
      ]) {
        assertLongBatch(
          ets_select_1(
            orderedContinuation(table, integer(lastKey), limit, {end, reverse}),
          ),
          range(first, last),
          endOfTable,
        );
      }
    });

    it("looks at the end after each 1,000 objects with the limit 0", () => {
      const table = numberedTable(3000);

      for (const [lastKey, end, reverse, first, last] of [
        [2500, integer(2000), 0, 1500, 2499],
        [2500, integer(1501), 0, 1500, 2499],
        [2500, integer(1500), 0, 500, 2499],
        [2500, integer(500), 0, 1, 2499],
        [2500, nil, 0, 1, 2499],
        [500, integer(1000), 1, 1500, 501],
        [500, integer(1499), 1, 1500, 501],
        [500, integer(1500), 1, 2500, 501],
        [500, integer(2500), 1, 3000, 501],
      ]) {
        const result = ets_select_1(
          orderedContinuation(table, integer(lastKey), 0, {end, reverse}),
        );

        assert.deepStrictEqual(Type.listToArray(result), range(first, last));
      }
    });

    it("counts the objects that don't match toward the 1,000", () => {
      const table = numberedTable(3000);
      const numbers = range(1500, 1501);

      const spec = ets_match_spec_compile(
        Type.list(
          numbers.map((number) =>
            tuple([tuple([number]), nil, Type.list([number])]),
          ),
        ),
      );

      const next = (lastKey, end) =>
        ets_select_1(
          orderedContinuation(table, integer(lastKey), 5, {end, spec}),
        );

      // The one at the pause is still in the batch, the next one isn't.
      assert.deepStrictEqual(
        next(500, integer(1000)),
        tuple([Type.list(numbers.slice(0, 1)), endOfTable]),
      );

      assert.strictEqual(next(499, integer(1000)), endOfTable);

      assert.deepStrictEqual(
        next(499, nil),
        tuple([Type.list(numbers), endOfTable]),
      );
    });

    it("doesn't look at the end when the limit is reached at the 1,000th object", () => {
      const table = numberedTable(3000);

      const continuation = orderedContinuation(table, integer(500), 1000, {
        end: integer(1000),
      });

      assertLongBatch(
        ets_select_1(continuation),
        range(501, 1500),
        withElements(continuation, [[1, integer(1500)]]),
      );
    });

    it("has no continuation when the table ends at a 1,000th object", () => {
      for (const [count, hasContinuation] of [
        [999, true],
        [1000, false],
        [1001, true],
        [2000, false],
      ]) {
        const table = numberedTable(count + 2);

        // Nothing stops the walk in both cases.
        for (const [limit, got] of [
          [-1, 0],
          [3, 5],
        ]) {
          for (const [lastKey, reverse, first, last] of [
            [2, 0, 3, count + 2],
            [count + 1, 1, count, 1],
          ]) {
            const continuation = orderedContinuation(
              table,
              integer(lastKey),
              limit,
              {got, reverse},
            );

            const expectedContinuation = hasContinuation
              ? withElements(continuation, [
                  [1, integer(last)],
                  [7, integer(0)],
                ])
              : endOfTable;

            assertLongBatch(
              ets_select_1(continuation),
              range(first, last),
              expectedContinuation,
            );
          }
        }
      }
    });

    it("raises ArgumentError if an element is wrong", () => {
      const table = numberedTable(6);
      const continuation = orderedContinuation(table, integer(2), 2);

      const notSmall = [
        a,
        float(1.0),
        nil,
        integer(maxSmall + 1n),
        integer(minSmall - 1n),
      ];

      for (const [index, term] of [
        ...[3, 6, 7].flatMap((index) => notSmall.map((term) => [index, term])),
        ...[a, integer(0), tuple([]), Type.bitstring("abc")].map((term) => [
          5,
          term,
        ]),
      ]) {
        assertBoxedError(
          () => ets_select_1(withElements(continuation, [[index, term]])),
          "ArgumentError",
          message,
        );
      }
    });

    it("raises ArgumentError if the size is wrong or it's for a table of another type", () => {
      const spec = numberSpec();
      const table = numberedTable(6);
      const [zero, two] = [integer(0), integer(2)];

      for (const elements of [
        [table, two, nil, two, spec, nil, zero],
        [table, two, nil, two, spec, nil, zero, zero, zero],
        [table, zero, two, spec, nil, zero],
        [table, zero, two, spec, nil, zero, zero],
      ]) {
        assertBoxedError(
          () => ets_select_1(tuple(elements)),
          "ArgumentError",
          message,
        );
      }
    });

    // Client-only: on OTP 29.2 the same calls raise the same error, but they can crash the VM
    // later. With the limit 0 the results aren't turned around, so that case is tested on both
    // sides.
    it("raises ArgumentError as reverse/3 if the results it's given are an improper list", () => {
      const table = numberedTable(6);
      const accum = Type.improperList([x, y]);

      // The next continuation is in the args of the error.
      for (const [lastKey, nextKey] of [
        [2, 3],
        [6, null],
      ]) {
        const continuation = orderedContinuation(table, integer(lastKey), 2, {
          accum,
          got: 1,
        });

        assertBoxedError(
          () => ets_select_1(continuation),
          "ArgumentError",
          "argument error",
        );

        const error = raiseWithFrames(() => ets_select_1(continuation));
        const frame = error.stacktrace[0];

        assert.deepStrictEqual(
          [frame.module, frame.function],
          ["ets", "reverse"],
        );

        assert.deepStrictEqual(
          frame.arityOrArgs,
          Type.list(
            nextKey === null
              ? [accum, nil, endOfTable]
              : [
                  Type.improperList([integer(nextKey), x, y]),
                  nil,
                  withElements(continuation, [
                    [1, integer(nextKey)],
                    [5, nil],
                    [7, integer(0)],
                  ]),
                ],
          ),
        );
      }
    });
  });

  describe("select/1 with a hand-made continuation of the other types", () => {
    const HASHED_TYPES = ["bag", "duplicate_bag", "set"];

    const [k, x, y, z] = ["k", "x", "y", "z"].map((name) => atom(name));
    const maxSmall = 2n ** 59n - 1n;
    const message = buildArgumentErrorMsg(1, "invalid continuation");
    const minSmall = -(2n ** 59n);
    const nil = Type.list();
    const zero = integer(0);

    const [one, two, three] = [1, 2, 3].map((value) => integer(value));
    const objects = [
      tuple([b, two]),
      tuple([atom("c"), three]),
      tuple([a, one]),
    ];
    const improper = Type.improperList([x, y]);

    // A continuation, given the numbers as JS ones and the rest as a term.
    function hashedContinuation(
      table,
      slotIndex,
      limit,
      spec,
      rest,
      restSize,
      ...others
    ) {
      return tuple([
        table,
        integer(slotIndex),
        integer(limit),
        spec,
        rest,
        integer(restSize),
        ...others,
      ]);
    }

    // A compiled match spec that gives the whole objects.
    function objectSpec() {
      return ets_match_spec_compile(specFor([atom("_")]));
    }

    it("splits the results it's given without reading the table", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        for (const [slotIndex, limit, rest, restSize, batch, nextRest] of [
          [-1, 2, Type.list([x, y, z]), 3, Type.list([y, z]), [x]],
          [-1, 1, Type.list([x, y, z]), 3, Type.list([z]), [y, x]],
          [-5, 1, Type.list([x, y]), 2, Type.list([y]), [x]],
          [minSmall, 1, Type.list([x, y]), 2, Type.list([y]), [x]],
          // There's enough without reading, so the slot isn't checked.
          [0, 1, Type.list([x, y]), 2, Type.list([y]), [x]],
          [0, 1, Type.list([x]), 1, Type.list([x]), []],
          [maxSmall, 2, Type.list([x, y]), 2, Type.list([x, y]), []],
          // The size is wrong.
          [-1, 1, Type.list([x]), 2, nil, [x]],
          [0, 1, nil, 1, nil, []],
          [-1, 1, Type.list([x, y, z]), 2, Type.list([y, z]), [x]],
          [-1, 1, improper, 2, y, [x]],
          [
            -1,
            1,
            Type.improperList([x, y, z]),
            2,
            Type.improperList([y, z]),
            [x],
          ],
        ]) {
          assert.deepStrictEqual(
            ets_select_1(
              hashedContinuation(table, slotIndex, limit, spec, rest, restSize),
            ),
            tuple([
              batch,
              hashedContinuation(
                table,
                slotIndex,
                limit,
                spec,
                Type.list(nextRest),
                nextRest.length,
              ),
            ]),
          );
        }
      }
    });

    it("counts exactly when both the limit and the size of the rest are big", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        // Above 2^53 a JS number can't tell these two apart.
        const limit = maxSmall - 1n;

        assert.deepStrictEqual(
          ets_select_1(
            hashedContinuation(
              table,
              -1,
              limit,
              spec,
              Type.list([x, y]),
              maxSmall,
            ),
          ),
          tuple([
            Type.list([y]),
            hashedContinuation(table, -1, limit, spec, Type.list([x]), 1),
          ]),
        );
      }
    });

    it("gives the last batch without reading the table", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        for (const [limit, rest, restSize, expected] of [
          [2, Type.list([x, y]), 2, tuple([Type.list([x, y]), endOfTable])],
          [3, Type.list([x, y]), 2, tuple([Type.list([x, y]), endOfTable])],
          [1, nil, 0, endOfTable],
          // The size is wrong.
          [1, Type.list([x, y]), 0, tuple([Type.list([x, y]), endOfTable])],
          [1, nil, 1, endOfTable],
          [
            maxSmall,
            Type.list([x]),
            maxSmall,
            tuple([Type.list([x]), endOfTable]),
          ],
          [2, improper, 1, tuple([improper, endOfTable])],
        ]) {
          assert.deepStrictEqual(
            ets_select_1(
              hashedContinuation(table, -1, limit, spec, rest, restSize),
            ),
            expected,
          );
        }
      }
    });

    it("puts what it reads in front of the results it's given", () => {
      const spec = objectSpec();
      const [k1, k2, k3] = [one, two, three].map((number) =>
        tuple([k, number]),
      );

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTableWith(type, [k1, k2]);

        for (const [rest, restSize, expected] of [
          [nil, 0, Type.list([k1, k2])],
          [Type.list([x]), 1, Type.list([k1, k2, x])],
          [Type.list([x]), 0, Type.list([k1, k2, x])],
          [improper, 1, Type.improperList([k1, k2, x, y])],
        ]) {
          assert.deepStrictEqual(
            ets_select_1(hashedContinuation(table, 0, 9, spec, rest, restSize)),
            tuple([expected, endOfTable]),
          );
        }

        // The slot index is the client's own.
        const etsTable = ERTS.etsTables.find(table, "read");
        let nextSlotIndex = 1;

        while (etsTable.slot(nextSlotIndex - 1).length === 0) {
          ++nextSlotIndex;
        }

        const continuation = hashedContinuation(
          table,
          0,
          2,
          spec,
          Type.list([x]),
          1,
        );

        assert.deepStrictEqual(
          ets_select_1(continuation),
          tuple([
            Type.list([k2, x]),
            hashedContinuation(
              table,
              nextSlotIndex,
              2,
              spec,
              Type.list([k1]),
              1,
            ),
          ]),
        );

        ets_insert(table, k3);

        assert.deepStrictEqual(
          ets_select_1(continuation),
          tuple([
            Type.list([k3, x]),
            hashedContinuation(
              table,
              nextSlotIndex,
              2,
              spec,
              Type.list([k2, k1]),
              2,
            ),
          ]),
        );
      }
    });

    it("gives all that's left with the limit 0", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        const next = (slotIndex, rest, restSize) =>
          ets_select_1(
            hashedContinuation(table, slotIndex, 0, spec, rest, restSize),
          );

        for (const restSize of [0, 1, 5]) {
          const items = Type.listToArray(next(0, Type.list([x, y]), restSize));

          assert.sameDeepMembers(items.slice(0, 3), objects);
          assert.deepStrictEqual(items.slice(3), [x, y]);

          assert.deepStrictEqual(
            next(0, improper, restSize),
            Type.improperList(items),
          );
        }

        for (const rest of [nil, Type.list([x, y]), improper]) {
          assert.deepStrictEqual(next(-1, rest, 5), rest);
        }

        assert.deepStrictEqual(
          ets_select_1(
            hashedContinuation(newTable([atom(type)]), 0, 0, spec, nil, 0),
          ),
          nil,
        );
      }
    });

    it("carries over the table as it was given", () => {
      const name = atom("hologram_ets_test_hand_made");
      ets_new(name, Type.list([namedTable]));
      const spec = objectSpec();

      for (const table of [name, ets_whereis(name)]) {
        assert.deepStrictEqual(
          ets_select_1(
            hashedContinuation(table, -1, 1, spec, Type.list([x, y]), 2),
          ),
          tuple([
            Type.list([y]),
            hashedContinuation(table, -1, 1, spec, Type.list([x]), 1),
          ]),
        );
      }
    });

    // A walk of over 1,000 objects with an odd seventh element isn't tested in Elixir, because the
    // BEAM could release a table fixation it never took. The client never looks at the element.
    it("takes a seventh element that is a small integer", () => {
      const spec = objectSpec();
      const object = tuple([k, one]);

      for (const type of HASHED_TYPES) {
        for (const value of [0, 1, 2, -1, maxSmall, minSmall]) {
          const table = newTableWith(type, [object]);
          const term = integer(value);

          assert.deepStrictEqual(
            ets_select_1(
              hashedContinuation(
                table,
                -1,
                1,
                spec,
                Type.list([x, y]),
                2,
                term,
              ),
            ),
            tuple([
              Type.list([y]),
              hashedContinuation(table, -1, 1, spec, Type.list([x]), 1),
            ]),
          );

          assert.deepStrictEqual(
            ets_select_1(hashedContinuation(table, 0, 2, spec, nil, 0, term)),
            tuple([Type.list([object]), endOfTable]),
          );

          assert.deepStrictEqual(
            ets_select_1(hashedContinuation(table, 0, 0, spec, nil, 0, term)),
            Type.list([object]),
          );
        }
      }
    });

    it("raises ArgumentError if an element is wrong", () => {
      const spec = objectSpec();

      const notSmall = [
        a,
        float(1.0),
        nil,
        integer(maxSmall + 1n),
        integer(minSmall - 1n),
      ];

      const wrongElements = [
        ...[1, 2, 5, 6].flatMap((index) =>
          notSmall.map((term) => [index, term]),
        ),
        ...[2, 5].flatMap((index) =>
          [-1, minSmall].map((value) => [index, integer(value)]),
        ),
        ...[a, zero, tuple([]), Type.bitstring("abc")].map((term) => [4, term]),
      ];

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);
        const continuation = hashedContinuation(
          table,
          0,
          1,
          spec,
          nil,
          0,
          zero,
        );

        for (const [index, term] of wrongElements) {
          assertBoxedError(
            () => ets_select_1(tuple(continuation.with(index, term))),
            "ArgumentError",
            message,
          );
        }
      }
    });

    it("raises ArgumentError if the slot to read is past the last one", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        // The BEAM has another number of slots.
        const slotCount = ERTS.etsTables.find(table, "read").slotCount();

        for (const slotIndex of [slotCount, 1_000_000_000, maxSmall]) {
          for (const [limit, rest, restSize] of [
            [1, nil, 0],
            [2, Type.list([x]), 1],
            [0, nil, 0],
            [0, Type.list([x]), 1],
          ]) {
            assertBoxedError(
              () =>
                ets_select_1(
                  hashedContinuation(
                    table,
                    slotIndex,
                    limit,
                    spec,
                    rest,
                    restSize,
                  ),
                ),
              "ArgumentError",
              message,
            );
          }
        }
      }
    });

    it("raises ArgumentError if the results it's given end before the split", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        for (const [limit, rest, restSize] of [
          [1, nil, 2],
          [1, Type.list([x]), 3],
          [1, improper, 3],
          // Not in the Elixir test, because the BEAM allocates memory for that many results before it
          // looks at them, and that stops the whole VM.
          [1, Type.list([x]), maxSmall],
        ]) {
          assertBoxedError(
            () =>
              ets_select_1(
                hashedContinuation(table, -1, limit, spec, rest, restSize),
              ),
            "ArgumentError",
            message,
          );
        }
      }
    });

    it("raises ArgumentError if the size is wrong or it's for an ordered set", () => {
      const spec = objectSpec();

      for (const type of HASHED_TYPES) {
        const table = newTableWith(type, objects);

        for (const elements of [
          [table, zero, one, spec, nil],
          [table, zero, one, spec, nil, zero, zero, zero],
          [table, a, nil, one, spec, nil, zero, zero],
        ]) {
          assertBoxedError(
            () => ets_select_1(tuple(elements)),
            "ArgumentError",
            message,
          );
        }
      }
    });
  });

  describe("select/2, select_count/2 and select_reverse/2", () => {
    const any = atom("_");
    const exit = atom("EXIT");
    const one = integer(1);
    const var1 = atom("$1");
    const var2 = atom("$2");
    const wholeObject = atom("$_");

    const objectA = tuple([a, integer(1)]);
    const objectB = tuple([b, integer(2)]);
    const objectC = tuple([atom("c"), integer(3)]);
    const objects = [objectB, objectC, objectA];

    const failingCall = tuple([atom("hd"), var2]);

    // A clause with one body expression.
    function clause(head, body = wholeObject, guards = []) {
      return tuple([head, Type.list(guards), Type.list([body])]);
    }

    // Checks select_count/2 and select_reverse/2 against the result of select/2.
    function assertCountAndReverse(type, table, spec, result) {
      const results = Type.listToArray(result);

      assert.deepStrictEqual(
        ets_select_count(table, spec),
        integer(results.filter((term) => term === isTrue).length),
      );

      assert.deepStrictEqual(
        ets_select_reverse(table, spec),
        type === "ordered_set" ? Type.list(results.toReversed()) : result,
      );
    }

    // Checks the count in each type of table.
    function assertCounted(stored, clauses, expected) {
      for (const type of TABLE_TYPES) {
        assert.deepStrictEqual(
          ets_select_count(newTableWith(type, stored), Type.list(clauses)),
          integer(expected),
        );
      }
    }

    // Checks the results in each type of table. They're in key order only in an ordered set.
    function assertSelected(stored, clauses, expected, options = []) {
      const sort = (terms) => terms.toSorted(Interpreter.compareTerms);

      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, stored, options);
        const spec = Type.list(clauses);
        const result = ets_select(table, spec);

        assert.isTrue(Type.isProperList(result));

        if (type === "ordered_set") {
          assert.deepStrictEqual(Type.listToArray(result), expected);
        } else {
          assert.deepStrictEqual(
            sort(Type.listToArray(result)),
            sort(expected),
          );
        }

        assertCountAndReverse(type, table, spec, result);
      }
    }

    it("no results", () => {
      assertSelected(objects, [], []);
      assertSelected([], [clause(any)], []);
      assertSelected([], [clause(tuple([a, any]))], []);
      assertSelected(objects, [clause(tuple([any, integer(4)]))], []);
      assertSelected(objects, [clause(tuple([a, integer(4)]))], []);
    });

    it("a head that matches any object", () => {
      const all = [objectA, objectB, objectC];

      assertSelected(objects, [clause(any)], all);
      assertSelected(objects, [clause(var1, var1)], all);
    });

    it("the first clause that matches gives the result", () => {
      assertSelected(
        objects,
        [
          clause(tuple([b, any]), one),
          clause(tuple([any, var2]), var2),
          clause(any),
        ],
        [one, one, integer(3)],
      );
    });

    it("a failing guard skips the clause", () => {
      const clauses = [clause(tuple([any, var2]), one, [failingCall])];

      assertSelected(objects, clauses, []);

      assertSelected(
        objects,
        [...clauses, clause(tuple([var1, any]), var1)],
        [a, b, atom("c")],
      );
    });

    it("a failing body gives EXIT", () => {
      assertSelected(
        objects,
        [clause(tuple([any, var2]), failingCall)],
        [exit, exit, exit],
      );
    });

    it("bound keys", () => {
      assertSelected(objects, [clause(tuple([b, any]))], [objectB]);

      assertSelected(
        objects,
        [clause(tuple([atom("c"), any])), clause(tuple([a, any]))],
        [objectA, objectC],
      );
    });

    it("keypos other than 1", () => {
      const keypos = tuple([atom("keypos"), integer(2)]);

      assertSelected(
        objects,
        [clause(tuple([any, integer(3)])), clause(tuple([var1, one]))],
        [objectA, objectC],
        [keypos],
      );

      // The head is too small to have a key.
      assertSelected(objects, [clause(tuple([a]))], [], [keypos]);
    });

    it("heads that can't match", () => {
      const clauses = [clause(tuple([])), clause(atom("foo"))];

      assertSelected(objects, clauses, []);

      assertSelected(objects, [clause(tuple([b, any])), ...clauses], [objectB]);
    });

    it("a bound key next to a head with no bound key", () => {
      assertSelected(
        objects,
        [clause(tuple([b, any])), clause(tuple([any, one]))],
        [objectA, objectB],
      );
    });

    it("keys that are containers", () => {
      const map = Type.map([
        [a, one],
        [b, one],
      ]);

      const tupleObject = tuple([tuple([a, one]), one]);
      const mapObject = tuple([map, one]);
      const emptyListObject = tuple([Type.list(), one]);
      const listObject = tuple([Type.list([a, one]), one]);
      const nestedObject = tuple([Type.list([tuple([map])]), one]);

      const stored = [
        nestedObject,
        listObject,
        emptyListObject,
        mapObject,
        tupleObject,
      ];

      const smallerMap = Type.map([[a, one]]);

      for (const [key, expected] of [
        [tuple([a, one]), tupleObject],
        [tuple([a, var1]), tupleObject],
        [tuple([any, one]), tupleObject],
        [smallerMap, mapObject],
        [Type.list(), emptyListObject],
        [Type.list([a, one]), listObject],
        [Type.list([a, var1]), listObject],
        [Type.improperList([a, any]), listObject],
        [Type.list([tuple([smallerMap])]), nestedObject],
      ]) {
        assertSelected(stored, [clause(tuple([key, any]))], [expected]);
      }
    });

    it("keys given in part", () => {
      const two = integer(2);
      const [item, team, user, zone] = ["item", "team", "user", "zone"].map(
        (name) => atom(name),
      );

      const item1 = tuple([item, one]);
      const item2 = tuple([item, two]);
      const user1 = tuple([user, one]);
      const user2 = tuple([user, two]);
      const zone1 = tuple([zone, one]);
      const nestedItem = tuple([item1, one]);
      const nestedUser1 = tuple([user1, one]);
      const nestedUser2 = tuple([user2, two]);
      const nestedZone = tuple([zone1, one]);
      const listItem = Type.list([item, one]);
      const listUser1 = Type.list([user, one]);
      const listUser2 = Type.list([user, two, one]);
      const listZone = Type.list([zone, one]);

      const stored = [
        listUser2,
        nestedZone,
        user2,
        tuple([user, one, one]),
        zone1,
        listItem,
        item1,
        nestedUser1,
        tuple([user]),
        listZone,
        user1,
        nestedItem,
        listUser1,
        item2,
        nestedUser2,
      ].map((key) => tuple([key, a]));

      for (const [keys, expected] of [
        [[tuple([user, any])], [user1, user2]],
        [[tuple([tuple([user, any]), any])], [nestedUser1, nestedUser2]],
        [[Type.improperList([user, any])], [listUser1, listUser2]],
        [[Type.improperList([user, one, any])], [listUser1]],
        [
          [tuple([any, one])],
          [item1, user1, zone1, nestedItem, nestedUser1, nestedZone],
        ],
        // The keys with user are between the two groups.
        [
          [tuple([zone, any]), tuple([item, any])],
          [item1, item2, zone1],
        ],
        [
          [tuple([user, any]), item1],
          [item1, user1, user2],
        ],
        [[tuple([team, any])], []],
      ]) {
        assertSelected(
          stored,
          keys.map((key) => clause(tuple([key, any]))),
          expected.map((key) => tuple([key, a])),
        );
      }
    });

    it("a key that is equal but not strictly equal", () => {
      const object = tuple([float(1.0), a]);
      const integerClause = clause(tuple([one, any]));
      const floatClause = clause(tuple([float(1.0), any]));

      assertSelected([object], [integerClause], []);
      assertSelected([object], [floatClause, integerClause], [object]);
      assertSelected([object], [integerClause, floatClause], [object]);
    });

    // The BEAM picks the wrong range of keys in an ordered set, and the client does the same.
    it("keys whose range misses objects in an ordered set", () => {
      const two = integer(2);
      const pair = tuple([tuple([one, two]), two]);
      const triple = tuple([tuple([one, two, integer(3)]), one]);
      const floatPair = tuple([float(1.0), one]);
      const floatTriple = tuple([float(1.0), one, integer(5)]);
      const anyTail = Type.improperList([one, any]);
      const anyTailPair = tuple([anyTail, two]);

      for (const [key1, key2, storedKeys, expected, expectedReversed] of [
        [tuple([one, two]), floatPair, [floatPair], [], [floatPair]],
        [pair, triple, [pair, triple], [triple], [pair]],
        [
          tuple([one, two, any]),
          tuple([float(1.0), one, any]),
          [floatTriple],
          [],
          [floatTriple],
        ],
        [
          tuple([anyTail, integer(3)]),
          tuple([Type.improperList([one, var1]), two]),
          [anyTailPair],
          [],
          [anyTailPair],
        ],
      ]) {
        const clauses = [key1, key2].map((key) => clause(tuple([key, any])));

        const countClauses = [key1, key2].map((key) =>
          clause(tuple([key, any]), isTrue),
        );

        for (const type of TABLE_TYPES) {
          const isOrdered = type === "ordered_set";

          for (const [specClauses, countSpecClauses, foundKeys] of [
            [clauses, countClauses, isOrdered ? expected : storedKeys],
            [
              clauses.toReversed(),
              countClauses.toReversed(),
              isOrdered ? expectedReversed : storedKeys,
            ],
          ]) {
            const table = newTableWith(
              type,
              storedKeys.map((key) => tuple([key, a])),
            );

            const spec = Type.list(specClauses);
            const result = ets_select(table, spec);

            assert.sameDeepMembers(
              Type.listToArray(result),
              foundKeys.map((key) => tuple([key, a])),
            );

            assertCountAndReverse(type, table, spec, result);

            assert.deepStrictEqual(
              ets_select_count(table, Type.list(countSpecClauses)),
              integer(foundKeys.length),
            );
          }
        }
      }
    });

    // The key is out of the range, but only past the wildcard that is the tail of a list in one end.
    it("a range with a wildcard as a list tail in one end in an ordered set", () => {
      const key = (head, number) =>
        tuple([Type.improperList([head, any]), integer(number)]);

      const lowest = tuple([Type.list([integer(0)]), one]);
      const highest = tuple([Type.list([integer(2)]), one]);

      for (const [storedKey, otherKeys] of [
        [key(one, 1), [key(float(1.0), 3), highest]],
        [key(one, 3), [key(float(1.0), 1), lowest]],
      ]) {
        const table = newTableWith("ordered_set", [tuple([storedKey, a])]);

        const clauses = [...otherKeys, storedKey].map((headKey) =>
          clause(tuple([headKey, any])),
        );

        assert.deepStrictEqual(
          ets_select(table, Type.list(clauses)),
          Type.list(),
        );
      }
    });

    // Client-only: the server can miss some of these objects, depending on the order of the inserts.
    // The client always keeps them all.
    it("a stored key with a wildcard as a list tail", () => {
      const key = (tail, number) =>
        tuple([Type.improperList([a, tail]), integer(number)]);

      const low = key(atom("A"), 5);
      const high = key(b, 5);

      // The keys are in key order. The searches for the two ends of the range land on a key with a
      // wildcard that is below the lower end in the first table, and above the upper end in the second.
      for (const [storedKeys, expected] of [
        [
          [low, key(any, 3), key(any, 5), key(any, 7), high],
          [low, key(any, 5), high],
        ],
        [
          [low, key(any, 6), key(any, 7), high, key(b, 6)],
          [low, high],
        ],
      ]) {
        const table = newTableWith(
          "ordered_set",
          storedKeys.map((storedKey) => tuple([storedKey, a])),
        );

        assert.deepStrictEqual(
          ets_select(table, Type.list([clause(tuple([key(any, 5), any]))])),
          Type.list(expected.map((storedKey) => tuple([storedKey, a]))),
        );
      }
    });

    // Its number wraps to a negative one, so it isn't a variable, but the BEAM scans the table for it.
    it("an atom like a variable as a head turns the range off", () => {
      const object = tuple([tuple([float(1.0), one]), a]);

      const clauses = [
        clause(tuple([tuple([one, integer(2)]), any])),
        clause(tuple([tuple([float(1.0), one]), any])),
        clause(atom("$2147483648")),
      ];

      assertSelected([object], clauses, [object]);
    });

    // The BEAM renumbers $30 to $0 in the head, but looks for the key with $30.
    it("a native record key whose variables are renumbered", () => {
      const record = (name) =>
        nativeRecordFixture([atom(name)], {fieldNames: ["x"]});

      const recordClause = clause(tuple([record("$30"), atom("$30")]), isTrue);
      const otherClause = clause(tuple([one, any]), isTrue);

      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, [tuple([record("$0"), one])]);
        const inRange = type === "ordered_set" ? [isTrue] : [];

        for (const [clauses, expected] of [
          [[recordClause], []],
          [[recordClause, otherClause], inRange],
        ]) {
          const spec = Type.list(clauses);
          const result = ets_select(table, spec);

          assert.deepStrictEqual(result, Type.list(expected));
          assertCountAndReverse(type, table, spec, result);
        }
      }
    });

    it("select_count/2 counts only the objects whose body gives true", () => {
      const isAboveOne = tuple([atom(">"), var2, one]);

      assertCounted(objects, [], 0);
      assertCounted(objects, [clause(any, isTrue)], 3);
      assertCounted(objects, [clause(any, one)], 0);
      assertCounted(objects, [clause(tuple([any, var2]), isAboveOne)], 2);
      assertCounted(objects, [clause(tuple([any, var2]), failingCall)], 0);
    });

    it("select_count/2 with bound keys", () => {
      assertCounted(
        objects,
        [
          clause(tuple([atom("c"), any]), isTrue),
          clause(tuple([a, any]), isTrue),
        ],
        2,
      );
    });

    it("select_count/2 with a repeated object", () => {
      for (const [type, expected] of [
        ["bag", 2],
        ["duplicate_bag", 3],
      ]) {
        const table = newTableWith(type, [objectA, objectB, objectA]);

        assert.deepStrictEqual(
          ets_select_count(table, Type.list([clause(any, isTrue)])),
          integer(expected),
        );
      }
    });

    it("select_reverse/2 gives reverse key order in an ordered set", () => {
      const table = newTableWith("ordered_set", objects);

      const boundClauses = [atom("c"), a, b].map((key) =>
        clause(tuple([key, any])),
      );

      for (const clauses of [[clause(any)], boundClauses]) {
        assert.deepStrictEqual(
          ets_select_reverse(table, Type.list(clauses)),
          Type.list([objectC, objectB, objectA]),
        );
      }
    });

    it("raises for a bad match spec, also when the table is empty", () => {
      let deep = Type.list();

      for (let i = 0; i < 20_000; ++i) {
        deep = Type.list([deep]);
      }

      const message = "not a valid match specification";
      const badExpression = tuple([one]);

      const badargCase = (spec) => [
        spec,
        "ArgumentError",
        buildArgumentErrorMsg(2, message),
      ];

      const systemLimitCase = (spec) => [
        spec,
        "SystemLimitError",
        `a system limit has been reached due to ${buildArgumentErrorMsg(2, message).replace("were found ", "")}`,
      ];

      const bodySpec = (...body) =>
        Type.list([tuple([any, Type.list(), Type.list(body)])]);

      for (const type of TABLE_TYPES) {
        for (const stored of [[], objects]) {
          const table = newTableWith(type, stored);

          for (const [spec, errorType, errorMessage] of [
            badargCase(a),
            badargCase(ets_match_spec_compile(Type.list([clause(any)]))),
            badargCase(Type.improperList([clause(any), a])),
            badargCase(Type.list([tuple([any, Type.list()])])),
            badargCase(Type.list([clause(any, one, [badExpression])])),
            badargCase(bodySpec(badExpression, deep)),
            systemLimitCase(bodySpec(deep)),
            systemLimitCase(bodySpec(deep, badExpression)),
            systemLimitCase(Type.list([clause(any, one, [deep])])),
          ]) {
            assertBoxedError(
              () => ets_select(table, spec),
              errorType,
              errorMessage,
            );
          }
        }
      }
    });

    // The match spec is wrong too, but only the table is reported.
    it("raises ArgumentError if the table can't be read", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [one, "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_select(table, a),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });

    it("select_count/2 and select_reverse/2 raise the errors of select/2", () => {
      let deep = Type.list();

      for (let i = 0; i < 20_000; ++i) {
        deep = Type.list([deep]);
      }

      const table = newTableWith("set", objects);
      const specMessage = buildArgumentErrorMsg(
        2,
        "not a valid match specification",
      );

      for (const fun of [ets_select_count, ets_select_reverse]) {
        assertBoxedError(() => fun(table, a), "ArgumentError", specMessage);

        assertBoxedError(
          () => fun(table, Type.list([clause(any, deep)])),
          "SystemLimitError",
          `a system limit has been reached due to ${specMessage.replace("were found ", "")}`,
        );

        assertBoxedError(
          () => fun(tableName, a),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier does not refer to an existing ETS table",
          ),
        );
      }
    });

    // Client-only: the test counts what the port reads from the client's table.
    it("goes through all objects only when a key isn't bound", () => {
      for (const type of TABLE_TYPES) {
        for (const select of [
          ets_select,
          ets_select_count,
          ets_select_reverse,
        ]) {
          const table = newTableWith(type, objects);
          const etsTable = ERTS.etsTables.find(table, "read");
          let scanCount = 0;

          etsTable.allObjects = () => {
            ++scanCount;
            return [];
          };

          select(
            table,
            Type.list([clause(tuple([a, any])), clause(tuple([]))]),
          );

          assert.strictEqual(scanCount, 0);

          // The variable's number makes the BEAM renumber the variables, which doesn't change the keys.
          for (const key of [
            a,
            nativeRecordFixture([a], {fieldNames: ["x"]}),
          ]) {
            select(table, Type.list([clause(tuple([key, atom("$30")]))]));
          }

          assert.strictEqual(scanCount, 0);

          select(
            table,
            Type.list([clause(tuple([a, any])), clause(tuple([var1, any]))]),
          );

          assert.strictEqual(scanCount, 1);
        }
      }
    });

    // Client-only: the test counts what the port reads from the client's table.
    it("reads only the range of a key given in part in an ordered set", () => {
      const groupOf = (name, count) =>
        Array.from({length: count}, (_item, i) =>
          tuple([tuple([atom(name), integer(i)]), a]),
        );

      const users = groupOf("user", 10);

      const stored = [
        ...groupOf("item", 2 * EtsTable.MAX_CHUNK_SIZE),
        ...users,
        ...groupOf("zone", 10),
      ];

      const spec = Type.list([
        clause(tuple([tuple([atom("user"), any]), any])),
      ]);

      for (const type of TABLE_TYPES) {
        for (const select of [
          ets_select,
          ets_select_count,
          ets_select_reverse,
        ]) {
          const table = newTableWith(type, stored);
          const etsTable = ERTS.etsTables.find(table, "read");
          const ranges = [];
          let scanCount = 0;

          etsTable.allObjects = () => {
            ++scanCount;
            return [];
          };

          etsTable.objectsInRange = (...args) => {
            const range = EtsTable.prototype.objectsInRange.apply(
              etsTable,
              args,
            );

            ranges.push(range);
            return range;
          };

          select(table, spec);

          const isOrdered = type === "ordered_set";

          assert.deepStrictEqual(ranges, isOrdered ? [users] : []);
          assert.strictEqual(scanCount, isOrdered ? 0 : 1);
        }
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      for (const name of ["select", "select_count", "select_reverse"]) {
        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          name,
          [tableName, Type.list()],
          "_select",
          4,
        );
      }
    });
  });

  describe("select/3", () => {
    const any = atom("_");
    const one = integer(1);
    const two = integer(2);
    const three = integer(3);
    const c = atom("c");
    const item = atom("item");
    const k = atom("k");
    const user = atom("user");
    const var1 = atom("$1");
    const var2 = atom("$2");
    const zero = integer(0);

    const objectA = tuple([a, one]);
    const objectB = tuple([b, two]);
    const objectC = tuple([c, three]);
    const objects = [objectB, objectC, objectA];

    const specMessage = "not a valid match specification";

    const sort = (terms) => terms.toSorted(Interpreter.compareTerms);

    // A clause with one body expression.
    function clause(head, body = atom("$_"), guards = []) {
      return tuple([head, Type.list(guards), Type.list([body])]);
    }

    function deepList() {
      let deep = Type.list();

      for (let i = 0; i < 20_000; ++i) {
        deep = Type.list([deep]);
      }

      return deep;
    }

    // The result of a call that reaches the end of the table with a batch.
    function lastBatch(batch) {
      return tuple([Type.list(batch), endOfTable]);
    }

    it("a limit under, equal to and over the number of matches", () => {
      for (const type of TABLE_TYPES) {
        for (const head of [any, tuple([any, var1])]) {
          const table = newTableWith(type, objects);
          const spec = specFor([head]);

          for (const limit of [1, 2, 3]) {
            const batch = Type.listToArray(
              ets_select_3(table, spec, integer(limit))[0],
            );

            assert.strictEqual(batch.length, limit);
            assert.includeDeepMembers(objects, batch);
          }

          for (const limit of [4, 2n ** 59n - 1n]) {
            const [batch, rest] = ets_select_3(table, spec, integer(limit));

            assert.deepStrictEqual(sort(Type.listToArray(batch)), [
              objectA,
              objectB,
              objectC,
            ]);

            assert.strictEqual(rest, endOfTable);
          }
        }
      }
    });

    it("gives the results of the match spec", () => {
      const spec = Type.list([
        clause(tuple([b, any])),
        clause(tuple([var1, var2]), var1, [tuple([atom(">"), var2, one])]),
      ]);

      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);
        const [batch, rest] = ets_select_3(table, spec, three);

        assert.deepStrictEqual(sort(Type.listToArray(batch)), [c, objectB]);
        assert.strictEqual(rest, endOfTable);
      }
    });

    it("no results", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);

        for (const spec of [
          Type.list(),
          specFor([tuple([any, integer(4)])]),
          specFor([tuple([a, integer(4)])]),
          specFor([tuple([atom("d"), any])]),
          specFor([tuple([]), atom("foo")]),
        ]) {
          assert.strictEqual(ets_select_3(table, spec, one), endOfTable);
        }

        const emptyTable = newTable([atom(type)]);

        for (const spec of [
          Type.list(),
          specFor([any]),
          specFor([tuple([a, any])]),
        ]) {
          assert.strictEqual(ets_select_3(emptyTable, spec, one), endOfTable);
        }
      }
    });

    it("a bound key", () => {
      const spec = specFor([tuple([b, any]), tuple([])]);

      for (const type of TABLE_TYPES) {
        for (const limit of [one, two]) {
          assert.deepStrictEqual(
            ets_select_3(newTableWith(type, objects), spec, limit),
            lastBatch([objectB]),
          );
        }
      }
    });

    it("an ordered set gives the objects in key order, and where to go on from", () => {
      const table = newTableWith("ordered_set", objects);
      const nil = Type.list();
      const boundHeads = [tuple([c, any]), tuple([a, any])];

      for (const [heads, limit, batch, lastKey, end] of [
        [[any], 1, [objectA], a, nil],
        [[any], 2, [objectA, objectB], b, nil],
        // A full batch has a continuation also at the end of the table.
        [[any], 3, [objectA, objectB, objectC], c, nil],
        [[tuple([any, two])], 1, [objectB], b, nil],
        [[tuple([b, any]), tuple([any, one])], 1, [objectA], a, nil],
        [boundHeads, 1, [objectA], a, c],
        [boundHeads, 2, [objectA, objectC], c, c],
        // The range ends with a key the BEAM takes for no end.
        [[tuple([b, any]), tuple([nil, any])], 1, [objectB], b, nil],
      ]) {
        assertBatch(
          ets_select_3(table, specFor(heads), integer(limit)),
          batch,
          [table, lastKey, end, integer(limit), null, nil, zero, zero],
        );
      }
    });

    it("a key given in part in an ordered set", () => {
      const keyed = (name, number) => tuple([tuple([name, number]), a]);
      const users = [one, two, three].map((number) => keyed(user, number));
      const userKey = tuple([user, any]);
      const spec = specFor([tuple([userKey, any])]);

      const table = newTableWith("ordered_set", [
        keyed(item, one),
        ...users,
        keyed(atom("zone"), one),
      ]);

      for (const limit of [two, three]) {
        assertBatch(ets_select_3(table, spec, limit), users.slice(0, limit), [
          table,
          tuple([user, limit]),
          userKey,
          limit,
          null,
          Type.list(),
          zero,
          zero,
        ]);
      }

      assert.deepStrictEqual(
        ets_select_3(table, spec, integer(4)),
        lastBatch(users),
      );

      assert.strictEqual(
        ets_select_3(
          table,
          specFor([tuple([tuple([atom("team"), any]), any])]),
          one,
        ),
        endOfTable,
      );
    });

    it("equal integer and float keys in an ordered set", () => {
      const object = tuple([float(1.0), a]);
      const table = newTableWith("ordered_set", [object, tuple([two, b])]);
      const integerHead = tuple([one, any]);
      const floatHead = tuple([float(1.0), any]);

      for (const [heads, expected] of [
        [[integerHead], endOfTable],
        [[floatHead], lastBatch([object])],
        [[integerHead, floatHead], lastBatch([object])],
        [[floatHead, integerHead], lastBatch([object])],
      ]) {
        assert.deepStrictEqual(
          ets_select_3(table, specFor(heads), one),
          expected,
        );
      }
    });

    // The BEAM picks the wrong range of keys, and the client does the same.
    it("keys whose range is a single key in an ordered set", () => {
      const key = tuple([one, two]);
      const otherKey = tuple([float(1.0), one]);
      const object = tuple([key, a]);
      const table = newTableWith("ordered_set", [object, tuple([otherKey, b])]);

      assert.deepStrictEqual(
        ets_select_3(
          table,
          specFor([tuple([key, any]), tuple([otherKey, any])]),
          one,
        ),
        lastBatch([object]),
      );
    });

    // The key is below the lower end of the range, but only past the wildcard that is their tail.
    it("a stored key with a wildcard as a list tail in an ordered set", () => {
      const key = tuple([Type.improperList([one, any]), one]);
      const lowerEnd = tuple([Type.improperList([float(1.0), any]), three]);
      const table = newTableWith("ordered_set", [tuple([key, a])]);

      assert.strictEqual(
        ets_select_3(
          table,
          specFor([tuple([lowerEnd, any]), tuple([key, any])]),
          one,
        ),
        endOfTable,
      );
    });

    // The BEAM renumbers $30 to $0 in the head, but looks for the key with $30.
    it("a native record key whose variables are renumbered", () => {
      const record = (name) =>
        nativeRecordFixture([atom(name)], {fieldNames: ["x"]});

      const object = tuple([record("$0"), one]);
      const recordHead = tuple([record("$30"), atom("$30")]);

      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, [object]);

        assert.strictEqual(
          ets_select_3(table, specFor([recordHead]), one),
          endOfTable,
        );

        const result = ets_select_3(
          table,
          specFor([recordHead, tuple([one, any])]),
          one,
        );

        if (type === "ordered_set") {
          assertBatch(
            result,
            [object],
            [
              table,
              record("$0"),
              record("$30"),
              one,
              null,
              Type.list(),
              zero,
              zero,
            ],
          );
        } else {
          assert.strictEqual(result, endOfTable);
        }
      }

      // The range is a single key.
      const pair = tuple([one, two]);
      const pairObject = tuple([pair, a]);

      const spec = specFor([
        tuple([pair, any]),
        tuple([tuple([float(1.0), record("$30")]), atom("$30")]),
      ]);

      assert.deepStrictEqual(
        ets_select_3(newTableWith("ordered_set", [pairObject]), spec, one),
        lastBatch([pairObject]),
      );
    });

    it("several objects with one key", () => {
      const stored = Array.from({length: 7}, (_item, i) =>
        tuple([k, integer(i + 1)]),
      );

      for (const type of ["bag", "duplicate_bag"]) {
        for (const head of [any, tuple([k, any])]) {
          const table = newTableWith(type, stored);
          const spec = specFor([head]);

          for (let limit = 1; limit <= 6; ++limit) {
            const result = ets_select_3(table, spec, integer(limit));

            // The slot index is the client's own when the key isn't bound.
            assertBatch(result, stored.slice(7 - limit), [
              table,
              result[1][1],
              integer(limit),
              null,
              Type.list(stored.slice(0, 7 - limit)),
              integer(7 - limit),
            ]);
          }

          assert.deepStrictEqual(
            ets_select_3(table, spec, integer(7))[0],
            Type.list(stored),
          );

          assert.deepStrictEqual(
            ets_select_3(table, spec, integer(8)),
            lastBatch(stored),
          );
        }
      }
    });

    it("the continuation for a bound key with several objects", () => {
      const [k1, k2, k3] = [one, two, three].map((number) =>
        tuple([k, number]),
      );

      const spec = specFor([tuple([k, any])]);

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTableWith(type, [k1, tuple([atom("j"), one]), k2, k3]);

        assertBatch(
          ets_select_3(table, spec, two),
          [k2, k3],
          [table, integer(-1), two, null, Type.list([k1]), one],
        );

        assert.deepStrictEqual(
          ets_select_3(table, spec, three),
          lastBatch([k1, k2, k3]),
        );
      }
    });

    // Only an ordered set keeps the table as it was given.
    it("a named table in the continuation", () => {
      const name = atom("hologram_ets_test_select_3");
      const spec = specFor([tuple([any, any])]);

      for (const type of TABLE_TYPES) {
        ets_new(name, Type.list([atom(type), namedTable]));
        const reference = ets_whereis(name);

        ets_insert(
          name,
          Type.list(
            Array.from({length: 2000}, (_item, i) =>
              tuple([integer(i + 1), a]),
            ),
          ),
        );

        for (const table of [name, reference]) {
          const [batch, continuation] = ets_select_3(table, spec, one);

          assert.strictEqual(Type.listLength(batch), 1);

          assert.deepStrictEqual(
            continuation[0],
            type === "ordered_set" ? table : reference,
          );
        }

        ets_delete_1(name);
      }
    });

    it("raises ArgumentError for a bad limit", () => {
      const spec = specFor([any]);

      for (const type of TABLE_TYPES) {
        for (const [limit, message] of [
          [zero, buildArgumentErrorMsg(3, "out of range")],
          [integer(-1), buildArgumentErrorMsg(3, "out of range")],
          [float(1.0), buildArgumentErrorMsg(3, "not an integer")],
          [a, buildArgumentErrorMsg(3, "not an integer")],
          [integer(2n ** 59n), "argument error"],
          [integer(2n ** 64n), "argument error"],
        ]) {
          for (const stored of [[], objects]) {
            const table = newTableWith(type, stored);

            assertBoxedError(
              () => ets_select_3(table, spec, limit),
              "ArgumentError",
              message,
            );
          }
        }
      }
    });

    it("raises for a bad match spec, also when the table is empty", () => {
      const deepSpec = Type.list([clause(any, deepList())]);

      for (const type of TABLE_TYPES) {
        for (const stored of [[], objects]) {
          const table = newTableWith(type, stored);

          for (const spec of [
            a,
            Type.improperList([clause(any), a]),
            Type.list([tuple([any, Type.list()])]),
            Type.list([clause(any, one, [tuple([one])])]),
            ERTS.uniqueReference(),
          ]) {
            assertBoxedError(
              () => ets_select_3(table, spec, one),
              "ArgumentError",
              buildArgumentErrorMsg(2, specMessage),
            );
          }

          // The error's message takes a compiled match spec for a valid one.
          const compiledSpec = ets_match_spec_compile(specFor([any]));

          assertBoxedError(
            () => ets_select_3(table, compiledSpec, one),
            "ArgumentError",
            "argument error",
          );

          assertBoxedError(
            () => ets_select_3(table, deepSpec, one),
            "SystemLimitError",
            "a system limit has been reached",
          );
        }
      }
    });

    it("raises ArgumentError if the table can't be read", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [one, "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_select_3(table, specFor([any]), one),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });

    it("checks the table first, then the limit, then the match spec", () => {
      const limitSpec = Type.list([clause(any, deepList())]);
      const table = newTable();

      const tableError = [
        1,
        "the table identifier does not refer to an existing ETS table",
      ];

      const specError = [2, specMessage];
      const limitError = [3, "out of range"];

      // The message has all of the bad arguments, but only a table that was checked is in it.
      for (const [args, errors] of [
        [
          [tableName, a, zero],
          [tableError, specError, limitError],
        ],
        [
          [table, a, zero],
          [specError, limitError],
        ],
        // The error's message takes an empty match spec for a bad one.
        [
          [table, Type.list(), zero],
          [specError, limitError],
        ],
      ]) {
        assertBoxedError(
          () => ets_select_3(...args),
          "ArgumentError",
          buildMultiArgumentErrorMsg(errors),
        );
      }

      // The match spec alone would raise a SystemLimitError.
      for (const args of [
        [tableName, limitSpec, one],
        [table, limitSpec, zero],
      ]) {
        assertBoxedError(
          () => ets_select_3(...args),
          "ArgumentError",
          "argument error",
        );
      }
    });

    // Client-only: the test counts what the port reads from the client's table.
    it("reads whole slots until it has enough results", () => {
      const spec = specFor([any]);

      for (const type of ["bag", "duplicate_bag", "set"]) {
        const table = newTableWith(
          type,
          Array.from({length: 2000}, (_item, i) => tuple([integer(i)])),
        );

        const etsTable = ERTS.etsTables.find(table, "read");
        const inSlots = (count) =>
          Array.from({length: count}, (_item, i) => etsTable.slot(i)).flat();

        const firstSlot = inSlots(1);
        assert.isAbove(firstSlot.length, 1);

        // The slot has more results than the limit.
        assertBatch(ets_select_3(table, spec, one), firstSlot.slice(-1), [
          table,
          one,
          one,
          null,
          Type.list(firstSlot.slice(0, -1)),
          integer(firstSlot.length - 1),
        ]);

        // The results of a later slot come first.
        const limit = integer(firstSlot.length + etsTable.slot(1).length);

        assertBatch(
          ets_select_3(table, spec, limit),
          [...etsTable.slot(1), ...firstSlot],
          [table, two, limit, null, Type.list(), zero],
        );

        assert.strictEqual(
          ets_select_3(table, spec, integer(2000))[1],
          endOfTable,
        );

        const slotIndexes = [];

        etsTable.slot = (index) => {
          slotIndexes.push(index);
          return EtsTable.prototype.slot.call(etsTable, index);
        };

        ets_select_3(table, spec, one);
        assert.deepStrictEqual(slotIndexes, [0]);
      }
    });

    // Client-only: the test counts what the port reads from the client's table.
    it("reads an ordered set only as far as it needs to", () => {
      const groupOf = (name) =>
        Array.from({length: 10}, (_item, i) =>
          tuple([tuple([name, integer(i)]), a]),
        );

      const table = newTableWith(
        "ordered_set",
        [item, user, atom("zone")].flatMap((name) => groupOf(name)),
      );

      const etsTable = ERTS.etsTables.find(table, "read");
      let readCount = 0;

      etsTable.objectsFrom = function* (isBelow) {
        for (const object of EtsTable.prototype.objectsFrom.call(
          etsTable,
          isBelow,
        )) {
          ++readCount;
          yield object;
        }
      };

      const spec = specFor([tuple([tuple([user, any]), any])]);

      ets_select_3(table, spec, three);
      assert.strictEqual(readCount, 3);

      // The first object past the end of the range stops the walk.
      readCount = 0;
      ets_select_3(table, spec, integer(100));
      assert.strictEqual(readCount, 11);
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace(
        "ets",
        Erlang_Ets,
        "select",
        [tableName, Type.list(), one],
        "_select_limit",
        4,
      );
    });
  });

  describe("select_replace/2", () => {
    const REPLACE_TABLE_TYPES = ["duplicate_bag", "ordered_set", "set"];

    const any = atom("_");
    const c = atom("c");
    const constant = atom("const");
    const element = atom("element");
    const five = integer(5);
    // One JS object, since the bytes and the hash it caches are compared too.
    const text = Type.bitstring("a");
    const var1 = atom("$1");
    const var2 = atom("$2");
    const wholeObject = atom("$_");
    const y = atom("y");
    const z = atom("z");

    const objectA = tuple([a, integer(1)]);
    const objectB = tuple([b, integer(2)]);
    const objectC = tuple([c, integer(3)]);
    const objects = [objectB, objectC, objectA];

    // A clause with one body expression.
    function clause(head, body = wholeObject, guards = []) {
      return tuple([head, Type.list(guards), Type.list([body])]);
    }

    // The body expression that builds a tuple.
    function built(...elements) {
      return tuple([tuple(elements)]);
    }

    function replace(table, clauses) {
      return ets_select_replace(table, Type.list(clauses));
    }

    // Checks the number of replaced objects and what's in each type of table after it.
    function assertReplaced(stored, clauses, count, expected, options = []) {
      for (const type of REPLACE_TABLE_TYPES) {
        const table = newTableWith(type, stored, options);

        assert.deepStrictEqual(replace(table, clauses), integer(count));
        assertLeft(table, expected);
      }
    }

    it("replaces nothing", () => {
      const keyKept = clause(tuple([var1, integer(4)]), built(var1, five));

      assertReplaced([], [keyKept], 0, []);
      assertReplaced(objects, [], 0, objects);
      assertReplaced(objects, [keyKept], 0, objects);

      assertReplaced(
        objects,
        [clause(tuple([a, integer(4)]), built(a, five))],
        0,
        objects,
      );

      assertReplaced(objects, [clause(tuple([]))], 0, objects);
    });

    it("replaces all objects", () => {
      const sum = tuple([atom("+"), var2, integer(10)]);

      assertReplaced(
        objects,
        [clause(tuple([var1, var2]), built(var1, sum))],
        3,
        [
          tuple([a, integer(11)]),
          tuple([b, integer(12)]),
          tuple([c, integer(13)]),
        ],
      );
    });

    it("counts an object replaced with an equal one", () => {
      assertReplaced(objects, [clause(any)], 3, objects);
    });

    it("a guard", () => {
      const guard = tuple([atom("<"), var2, integer(3)]);

      assertReplaced(
        objects,
        [clause(tuple([var1, var2]), built(var1, five), [guard])],
        2,
        [tuple([a, five]), tuple([b, five]), objectC],
      );
    });

    it("the first clause that matches decides", () => {
      const six = integer(6);

      assertReplaced(
        objects,
        [
          clause(tuple([b, any]), built(b, five)),
          clause(tuple([var1, any]), built(var1, six)),
        ],
        3,
        [tuple([a, six]), tuple([b, five]), tuple([c, six])],
      );
    });

    it("bound keys", () => {
      const six = integer(6);

      assertReplaced(
        objects,
        [
          clause(tuple([c, any]), built(c, five)),
          clause(tuple([a, any]), built(a, six)),
        ],
        2,
        [tuple([a, six]), objectB, tuple([c, five])],
      );
    });

    it("a failing call in the body gives EXIT", () => {
      const exit = atom("EXIT");
      const failingCall = tuple([atom("hd"), var2]);

      assertReplaced(
        objects,
        [clause(tuple([var1, var2]), built(var1, failingCall))],
        3,
        [tuple([a, exit]), tuple([b, exit]), tuple([c, exit])],
      );
    });

    it("an object of another size", () => {
      assertReplaced(objects, [clause(tuple([var1, any]), built(var1))], 3, [
        tuple([a]),
        tuple([b]),
        tuple([c]),
      ]);

      assertReplaced(
        objects,
        [clause(tuple([var1, var2]), built(var1, var2, var2))],
        3,
        [
          tuple([a, integer(1), integer(1)]),
          tuple([b, integer(2), integer(2)]),
          tuple([c, integer(3), integer(3)]),
        ],
      );
    });

    it("replaced objects of a duplicate bag stay in their places", () => {
      const one = integer(1);
      const two = integer(2);

      const table = newTableWith("duplicate_bag", [
        tuple([one, a]),
        tuple([two, a]),
        tuple([one, b]),
        tuple([one, a]),
      ]);

      assert.deepStrictEqual(
        replace(table, [clause(tuple([var1, a]), built(var1, z))]),
        integer(3),
      );

      assert.deepStrictEqual(
        ets_lookup(table, one),
        Type.list([tuple([one, z]), tuple([one, b]), tuple([one, z])]),
      );

      assert.deepStrictEqual(
        ets_lookup(table, two),
        Type.list([tuple([two, z])]),
      );

      assert.deepStrictEqual(ets_info_2(table, atom("size")), integer(4));
    });

    it("objects of a duplicate bag can become equal", () => {
      const one = integer(1);

      const table = newTableWith("duplicate_bag", [
        tuple([one, a]),
        tuple([one, b]),
      ]);

      assert.deepStrictEqual(
        replace(table, [clause(tuple([var1, any]), built(var1, z))]),
        integer(2),
      );

      assert.deepStrictEqual(
        ets_lookup(table, one),
        Type.list([tuple([one, z]), tuple([one, z])]),
      );
    });

    it("integer and float keys keep their types", () => {
      const orderedTable = newTableWith("ordered_set", [
        tuple([integer(1), a]),
        tuple([float(2.0), b]),
      ]);

      assert.deepStrictEqual(
        replace(orderedTable, [clause(tuple([var1, any]), built(var1, z))]),
        integer(2),
      );

      assert.deepStrictEqual(
        ets_select(orderedTable, Type.list([clause(any)])),
        Type.list([tuple([integer(1), z]), tuple([float(2.0), z])]),
      );

      // The head's key is only == to the stored one.
      assert.deepStrictEqual(
        replace(orderedTable, [
          clause(tuple([integer(2), any]), built(integer(2), y)),
        ]),
        integer(0),
      );

      assert.deepStrictEqual(
        ets_lookup(orderedTable, integer(2)),
        Type.list([tuple([float(2.0), z])]),
      );

      const table = newTableWith("set", [
        tuple([integer(1), a]),
        tuple([float(1.0), b]),
      ]);

      assert.deepStrictEqual(
        replace(table, [
          clause(tuple([float(1.0), any]), built(float(1.0), z)),
        ]),
        integer(1),
      );

      assert.deepStrictEqual(
        ets_lookup(table, integer(1)),
        Type.list([tuple([integer(1), a])]),
      );

      assert.deepStrictEqual(
        ets_lookup(table, float(1.0)),
        Type.list([tuple([float(1.0), z])]),
      );
    });

    it("a walk of a fixed table goes on from a replaced key", () => {
      for (const type of REPLACE_TABLE_TYPES) {
        const table = newTableWith(type, objects);
        ets_safe_fixtable(table, isTrue);
        const key = ets_first(table);
        const nextKey = ets_next(table, key);

        assert.deepStrictEqual(
          replace(table, [clause(tuple([key, any]), built(key, five))]),
          integer(1),
        );

        assert.deepStrictEqual(ets_info_2(table, atom("size")), integer(3));

        assert.deepStrictEqual(
          ets_lookup(table, key),
          Type.list([tuple([key, five])]),
        );

        assert.deepStrictEqual(ets_next(table, key), nextKey);
      }
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));
      ets_insert(table, objectA);

      assert.deepStrictEqual(
        replace(table, [clause(tuple([a, any]), built(a, five))]),
        integer(1),
      );

      assert.deepStrictEqual(
        ets_lookup(table, a),
        Type.list([tuple([a, five])]),
      );
    });

    it("accepts a body that surely keeps the key", () => {
      for (const [keypos, object, head, body, expected] of [
        // The object as it is
        [1, tuple([a, integer(1)]), any, wholeObject, tuple([a, integer(1)])],
        [1, tuple([a, integer(1)]), var1, wholeObject, tuple([a, integer(1)])],
        [
          1,
          tuple([a, integer(1)]),
          tuple([any, integer(1)]),
          wholeObject,
          tuple([a, integer(1)]),
        ],
        // Plain keys
        [
          1,
          tuple([a, integer(1)]),
          tuple([var1, any]),
          tuple([tuple([var1, five])]),
          tuple([a, five]),
        ],
        [
          1,
          tuple([a, integer(1)]),
          tuple([a, any]),
          tuple([tuple([a, five])]),
          tuple([a, five]),
        ],
        [
          1,
          tuple([float(1.0), integer(1)]),
          tuple([float(1.0), any]),
          tuple([tuple([float(1.0), five])]),
          tuple([float(1.0), five]),
        ],
        [
          1,
          tuple([text, integer(1)]),
          tuple([text, any]),
          tuple([tuple([text, five])]),
          tuple([text, five]),
        ],
        [
          1,
          tuple([Type.list(), integer(1)]),
          tuple([Type.list(), any]),
          tuple([tuple([Type.list(), five])]),
          tuple([Type.list(), five]),
        ],
        [
          1,
          tuple([atom("$01"), integer(1)]),
          tuple([atom("$01"), any]),
          tuple([constant, tuple([atom("$01"), five])]),
          tuple([atom("$01"), five]),
        ],
        [
          2,
          tuple([integer(1), a]),
          tuple([any, var2]),
          tuple([tuple([five, var2])]),
          tuple([five, a]),
        ],
        // Tuple keys
        [
          1,
          tuple([tuple([a, b]), integer(1)]),
          tuple([tuple([var1, b]), any]),
          tuple([tuple([tuple([tuple([var1, b])]), five])]),
          tuple([tuple([a, b]), five]),
        ],
        [
          1,
          tuple([tuple([]), integer(1)]),
          tuple([tuple([]), any]),
          tuple([tuple([tuple([tuple([])]), five])]),
          tuple([tuple([]), five]),
        ],
        // List keys
        [
          1,
          tuple([Type.list([integer(1), integer(2)]), integer(1)]),
          tuple([Type.list([integer(1), var1]), any]),
          tuple([tuple([Type.list([integer(1), var1]), five])]),
          tuple([Type.list([integer(1), integer(2)]), five]),
        ],
        [
          1,
          tuple([Type.list([integer(1), integer(2)]), integer(1)]),
          tuple([Type.improperList([integer(1), var1]), any]),
          tuple([tuple([Type.improperList([integer(1), var1]), five])]),
          tuple([Type.list([integer(1), integer(2)]), five]),
        ],
        [
          1,
          tuple([Type.list([integer(1), integer(2)]), integer(1)]),
          tuple([Type.list([integer(1), integer(2)]), any]),
          tuple([
            tuple([
              Type.improperList([
                integer(1),
                tuple([constant, Type.list([integer(2)])]),
              ]),
              five,
            ]),
          ]),
          tuple([Type.list([integer(1), integer(2)]), five]),
        ],
        // Constants
        [
          1,
          tuple([a, integer(1)]),
          tuple([a, any]),
          tuple([constant, tuple([a, tuple([five])])]),
          tuple([a, tuple([five])]),
        ],
        [
          1,
          tuple([tuple([a, Type.list([tuple([integer(1)])])]), integer(1)]),
          tuple([tuple([a, Type.list([tuple([integer(1)])])]), any]),
          tuple([
            constant,
            tuple([tuple([a, Type.list([tuple([integer(1)])])]), five]),
          ]),
          tuple([tuple([a, Type.list([tuple([integer(1)])])]), five]),
        ],
        [
          1,
          tuple([tuple([a, integer(1)]), integer(1)]),
          tuple([tuple([a, integer(1)]), any]),
          tuple([tuple([tuple([constant, tuple([a, integer(1)])]), five])]),
          tuple([tuple([a, integer(1)]), five]),
        ],
        // Only a part of the key is a constant
        [
          1,
          tuple([tuple([a, tuple([integer(1)]), b]), integer(1)]),
          tuple([tuple([var1, tuple([integer(1)]), var2]), any]),
          tuple([
            tuple([
              tuple([
                tuple([var1, tuple([constant, tuple([integer(1)])]), var2]),
              ]),
              five,
            ]),
          ]),
          tuple([tuple([a, tuple([integer(1)]), b]), five]),
        ],
        // The key read from the object
        [
          1,
          tuple([a, integer(1)]),
          tuple([any, any]),
          tuple([tuple([tuple([element, integer(1), wholeObject]), five])]),
          tuple([a, five]),
        ],
        [
          2,
          tuple([integer(1), a]),
          tuple([any, any]),
          tuple([tuple([five, tuple([element, integer(2), wholeObject])])]),
          tuple([five, a]),
        ],
      ]) {
        assertReplaced(
          [object],
          [clause(head, body)],
          1,
          [expected],
          [tuple([atom("keypos"), integer(keypos)])],
        );
      }
    });

    it("raises ArgumentError for a body that may change the key and replaces nothing", () => {
      const message = buildArgumentErrorMsg(
        2,
        "not a valid match specification",
      );

      const goodClause = clause(any);

      const clauses = [
        // The head has no key
        clause(any, tuple([tuple([a, five])])),
        clause(var1, tuple([tuple([a, five])])),
        clause(tuple([]), tuple([tuple([a, five])])),
        // Other keys
        clause(tuple([integer(1), any]), tuple([tuple([float(1.0), five])])),
        clause(tuple([float(1.0), any]), tuple([tuple([integer(1), five])])),
        clause(tuple([a, any]), tuple([tuple([b, five])])),
        clause(tuple([var1, var2]), tuple([tuple([var2, five])])),
        clause(tuple([var1, any]), tuple([tuple([a, five])])),
        // Atoms that aren't the matched term in a body
        clause(tuple([any, any]), tuple([tuple([any, five])])),
        clause(tuple([wholeObject, any]), tuple([tuple([wholeObject, five])])),
        clause(tuple([atom("$$"), any]), tuple([tuple([atom("$$"), five])])),
        clause(tuple([var1, any]), tuple([constant, tuple([var1, five])])),
        clause(
          tuple([var1, any]),
          tuple([tuple([tuple([constant, var1]), five])]),
        ),
        clause(
          tuple([Type.improperList([integer(1), var1]), any]),
          tuple([
            constant,
            tuple([Type.improperList([integer(1), var1]), five]),
          ]),
        ),
        // A map can match one with more pairs
        clause(tuple([Type.map(), any]), tuple([tuple([Type.map(), five])])),
        clause(
          tuple([Type.map([[a, integer(1)]]), any]),
          tuple([tuple([Type.map([[a, integer(1)]]), five])]),
        ),
        clause(
          tuple([Type.map([[a, integer(1)]]), any]),
          tuple([constant, tuple([Type.map([[a, integer(1)]]), five])]),
        ),
        // Tuple keys
        clause(
          tuple([tuple([a, integer(1)]), any]),
          tuple([tuple([tuple([a, integer(1)]), five])]),
        ),
        clause(
          tuple([tuple([a, integer(1)]), any]),
          tuple([tuple([tuple([tuple([a])]), five])]),
        ),
        clause(
          tuple([tuple([a, integer(1)]), any]),
          tuple([tuple([tuple([tuple([integer(1), a])]), five])]),
        ),
        clause(tuple([tuple([]), any]), tuple([tuple([tuple([]), five])])),
        clause(tuple([tuple([a]), any]), tuple([tuple([tuple([a]), five])])),
        clause(tuple([a, any]), tuple([tuple([tuple([tuple([a])]), five])])),
        clause(
          tuple([tuple([var1, var2]), any]),
          tuple([
            tuple([
              tuple([tuple([tuple([constant, integer(1)]), var2])]),
              five,
            ]),
          ]),
        ),
        // List keys
        clause(
          tuple([Type.list([integer(1), integer(2)]), any]),
          tuple([tuple([Type.list([integer(1)]), five])]),
        ),
        clause(
          tuple([Type.list([integer(1)]), any]),
          tuple([tuple([Type.list([integer(1), integer(2)]), five])]),
        ),
        clause(
          tuple([Type.list([integer(1), integer(2)]), any]),
          tuple([tuple([Type.list([integer(1), integer(3)]), five])]),
        ),
        clause(
          tuple([Type.improperList([integer(1), var1]), any]),
          tuple([tuple([Type.list([integer(1), var1]), five])]),
        ),
        clause(
          tuple([Type.list(), any]),
          tuple([tuple([Type.list([integer(1)]), five])]),
        ),
        clause(tuple([var1, any]), tuple([tuple([Type.list([var1]), five])])),
        // Calls
        clause(
          tuple([a, any]),
          tuple([tuple([tuple([atom("hd"), Type.list([a])]), five])]),
        ),
        clause(
          tuple([var1, any]),
          tuple([tuple([tuple([element, integer(2), wholeObject]), five])]),
        ),
        clause(
          tuple([var1, any]),
          tuple([tuple([tuple([element, integer(1), var1]), five])]),
        ),
        clause(
          tuple([var1, any]),
          tuple([tuple([tuple([element, float(1.0), wholeObject]), five])]),
        ),
        clause(
          tuple([var1, any]),
          tuple([
            constant,
            tuple([tuple([element, integer(1), wholeObject]), five]),
          ]),
        ),
        // No tuple with a key
        clause(tuple([var1, any]), isTrue),
        clause(tuple([var1, any]), var1),
        clause(tuple([var1, any]), Type.list([var1, five])),
        clause(tuple([var1, any]), tuple([])),
        clause(tuple([var1, any]), tuple([var1])),
        clause(tuple([var1, any]), tuple([tuple([])])),
        clause(tuple([var1, any]), tuple([constant, tuple([])])),
        clause(tuple([var1, any]), tuple([constant, a])),
        clause(tuple([var1, any]), tuple([var1, five])),
        // Wrong bodies and clauses
        tuple([tuple([var1, any]), Type.list(), Type.list()]),
        tuple([tuple([var1, any]), Type.list(), wholeObject]),
        tuple([
          tuple([var1, any]),
          Type.list(),
          Type.list([wholeObject, wholeObject]),
        ]),
        tuple([
          tuple([var1, any]),
          Type.list(),
          Type.improperList([wholeObject, a]),
        ]),
        tuple([any, Type.list([wholeObject])]),
        a,
      ];

      const specs = clauses.flatMap((badClause) => [
        Type.list([badClause]),
        Type.list([goodClause, badClause]),
      ]);

      for (const type of REPLACE_TABLE_TYPES) {
        for (const spec of [
          a,
          Type.improperList([goodClause, a]),
          goodClause,
          ...specs,
        ]) {
          const table = newTableWith(type, objects);

          assertBoxedError(
            () => ets_select_replace(table, spec),
            "ArgumentError",
            message,
          );

          assertLeft(table, objects);
        }
      }

      // The key is at keypos in both tuples.
      const table = newTableWith("set", objects, [
        tuple([atom("keypos"), integer(2)]),
      ]);

      for (const body of [
        built(var1, five),
        built(var2),
        built(five, tuple([element, integer(1), wholeObject])),
      ]) {
        assertBoxedError(
          () => replace(table, [clause(tuple([var1, var2]), body)]),
          "ArgumentError",
          message,
        );
      }

      assertLeft(table, objects);
    });

    it("checks the key before the rest of the match spec", () => {
      let deep = Type.list();

      for (let i = 0; i < 100_000; ++i) {
        deep = Type.list([deep]);
      }

      const message = buildArgumentErrorMsg(
        2,
        "not a valid match specification",
      );

      const limitMessage = `a system limit has been reached due to ${message.replace("were found ", "")}`;

      for (const type of REPLACE_TABLE_TYPES) {
        const table = newTableWith(type, objects);

        for (const [badClause, errorType, errorMessage] of [
          // A bad guard
          [
            clause(any, wholeObject, [tuple([integer(1)])]),
            "ArgumentError",
            message,
          ],
          [
            clause(tuple([var1, any]), built(a, deep)),
            "ArgumentError",
            message,
          ],
          [
            clause(tuple([var1, any]), built(var1, deep)),
            "SystemLimitError",
            limitMessage,
          ],
          [
            clause(tuple([deep, any]), built(deep, five)),
            "SystemLimitError",
            limitMessage,
          ],
        ]) {
          assertBoxedError(
            () => replace(table, [badClause]),
            errorType,
            errorMessage,
          );
        }

        assertLeft(table, objects);
      }
    });

    it("raises ArgumentError for a bag, whatever the match spec is", () => {
      const table = newTableWith("bag", objects);

      for (const spec of [Type.list(), a, Type.list([clause(any)])]) {
        assertBoxedError(
          () => ets_select_replace(table, spec),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "the table identifier refers to an ETS table of a type not supported by this operation",
          ),
        );
      }

      assertLeft(table, objects);
    });

    // The match spec is wrong too, but only the table is reported.
    it("raises ArgumentError if the table can't be written", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private", "protected"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_select_replace(table, a),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      const badGuard = tuple([integer(1)]);

      assertPortOnceInTrace(
        "ets",
        Erlang_Ets,
        "select_replace",
        [newTable(), Type.list([clause(any, wholeObject, [badGuard])])],
        "_select",
        4,
      );
    });
  });

  describe("select_reverse/1 and select_reverse/3", () => {
    const any = atom("_");
    const c = atom("c");
    const k = atom("k");
    const nil = Type.list();
    const one = integer(1);
    const two = integer(2);
    const three = integer(3);
    const var1 = atom("$1");
    const zero = integer(0);

    const objectA = tuple([a, one]);
    const objectB = tuple([b, two]);
    const objectC = tuple([c, three]);
    const objects = [objectB, objectC, objectA];

    // The batches of a select with a limit, as arrays, given the result of its first call.
    function batches(result) {
      const all = [];

      while (result !== endOfTable) {
        const [batch, continuation] = result;

        all.push(Type.listToArray(batch));
        result = ets_select_reverse_1(continuation);
      }

      return all;
    }

    function integers(numbers) {
      return numbers.map((number) => integer(number));
    }

    // A match spec that gives $1 for the head.
    function numberSpec(head) {
      return Type.list([tuple([head, Type.list(), Type.list([var1])])]);
    }

    it("goes through an ordered set from the last key to the first", () => {
      const table = newTableWith(
        "ordered_set",
        integers([3, 1, 7, 5, 2, 6, 4]).map((number) => tuple([number])),
      );

      for (const [limit, expected] of [
        [1, [[7], [6], [5], [4], [3], [2], [1]]],
        [2, [[7, 6], [5, 4], [3, 2], [1]]],
        [3, [[7, 6, 5], [4, 3, 2], [1]]],
        [7, [[7, 6, 5, 4, 3, 2, 1]]],
        [8, [[7, 6, 5, 4, 3, 2, 1]]],
      ]) {
        assert.deepStrictEqual(
          batches(
            ets_select_reverse_3(
              table,
              numberSpec(tuple([var1])),
              integer(limit),
            ),
          ),
          expected.map((batch) => integers(batch)),
        );
      }
    });

    it("goes through a large ordered set", () => {
      const numbers = Array.from({length: 3000}, (_item, i) => i + 1);

      const table = newTableWith(
        "ordered_set",
        numbers.map((number) => tuple([integer(number), integer(number % 3)])),
      );

      const result = batches(
        ets_select_reverse_3(
          table,
          numberSpec(tuple([var1, zero])),
          integer(700),
        ),
      );

      assert.deepStrictEqual(
        result.map((batch) => batch.length),
        [700, 300],
      );

      assert.deepStrictEqual(
        result.flat(),
        integers(numbers.filter((number) => number % 3 === 0).toReversed()),
      );
    });

    it("the continuations of an ordered set", () => {
      const table = newTableWith("ordered_set", objects);
      const boundHeads = [tuple([c, any]), tuple([a, any])];

      for (const [heads, batch1, lastKey1, batch2, lastKey2, end] of [
        [[any], [objectC], c, [objectB], b, nil],
        [boundHeads, [objectC], c, [objectA], a, a],
      ]) {
        const result1 = ets_select_reverse_3(table, specFor(heads), one);
        const result2 = ets_select_reverse_1(result1[1]);

        assertBatch(result1, batch1, [
          table,
          lastKey1,
          end,
          one,
          null,
          nil,
          one,
          zero,
        ]);

        assertBatch(result2, batch2, [
          table,
          lastKey2,
          end,
          one,
          null,
          nil,
          one,
          zero,
        ]);
      }
    });

    it("a key given in part in an ordered set", () => {
      const keyed = (name, number) =>
        tuple([tuple([atom(name), integer(number)]), a]);

      const userKey = tuple([atom("user"), any]);

      const table = newTableWith("ordered_set", [
        keyed("item", 1),
        ...[1, 2, 3, 4, 5].map((number) => keyed("user", number)),
        keyed("zone", 1),
      ]);

      const spec = numberSpec(tuple([tuple([atom("user"), var1]), any]));

      for (const [limit, expected] of [
        [1, [[5], [4], [3], [2], [1]]],
        [2, [[5, 4], [3, 2], [1]]],
        [5, [[5, 4, 3, 2, 1]]],
      ]) {
        assert.deepStrictEqual(
          batches(ets_select_reverse_3(table, spec, integer(limit))),
          expected.map((batch) => integers(batch)),
        );
      }

      assertBatch(
        ets_select_reverse_3(table, specFor([tuple([userKey, any])]), two),
        [keyed("user", 5), keyed("user", 4)],
        [
          table,
          tuple([atom("user"), integer(4)]),
          userKey,
          two,
          null,
          nil,
          one,
          zero,
        ],
      );
    });

    // The key is above the upper end of the range, but only past the wildcard that is their tail.
    it("a stored key with a wildcard as a list tail in an ordered set", () => {
      const key = tuple([Type.improperList([one, any]), three]);
      const upperEnd = tuple([Type.improperList([float(1.0), any]), one]);
      const table = newTableWith("ordered_set", [tuple([key, a])]);

      assert.strictEqual(
        ets_select_reverse_3(
          table,
          specFor([tuple([upperEnd, any]), tuple([key, any])]),
          one,
        ),
        endOfTable,
      );
    });

    it("a bound key", () => {
      for (const type of TABLE_TYPES) {
        assert.deepStrictEqual(
          ets_select_reverse_3(
            newTableWith(type, objects),
            specFor([tuple([b, any])]),
            one,
          ),
          tuple([Type.list([objectB]), endOfTable]),
        );
      }
    });

    it("no results", () => {
      for (const type of TABLE_TYPES) {
        const table = newTableWith(type, objects);

        for (const spec of [
          nil,
          specFor([tuple([any, integer(4)])]),
          specFor([tuple([])]),
        ]) {
          assert.strictEqual(
            ets_select_reverse_3(table, spec, one),
            endOfTable,
          );
        }

        assert.strictEqual(
          ets_select_reverse_3(newTable([atom(type)]), specFor([any]), one),
          endOfTable,
        );
      }
    });

    it("an ordered set that changes between the calls", () => {
      const table = newTableWith(
        "ordered_set",
        integers([2, 4, 6, 8, 10]).map((number) => tuple([number])),
      );

      const [batch1, continuation1] = ets_select_reverse_3(
        table,
        numberSpec(tuple([var1])),
        two,
      );

      assert.deepStrictEqual(batch1, Type.list(integers([10, 8])));

      // The last key and the next one go, and there are new keys on both sides of the last one.
      ets_delete_2(table, integer(8));
      ets_delete_2(table, integer(6));

      ets_insert(
        table,
        Type.list(integers([5, 7, 9]).map((number) => tuple([number]))),
      );

      const [batch2, continuation2] = ets_select_reverse_1(continuation1);
      assert.deepStrictEqual(batch2, Type.list(integers([7, 5])));

      const [batch3] = ets_select_reverse_1(continuation2);
      assert.deepStrictEqual(batch3, Type.list(integers([4, 2])));
    });

    it("the direction comes from the continuation", () => {
      const table = newTableWith(
        "ordered_set",
        integers([1, 2, 3, 4]).map((number) => tuple([number])),
      );

      const spec = numberSpec(tuple([var1]));
      const [, forward] = ets_select_3(table, spec, two);
      const [, backward] = ets_select_reverse_3(table, spec, two);

      for (const fun of [
        ets_match_1,
        ets_match_object_1,
        ets_select_1,
        ets_select_reverse_1,
      ]) {
        assert.deepStrictEqual(fun(forward)[0], Type.list(integers([3, 4])));
        assert.deepStrictEqual(fun(backward)[0], Type.list(integers([2, 1])));
      }
    });

    it("gives the same as select/3 in the other types", () => {
      const stored = [1, 2, 3, 4, 5].flatMap((number) => [
        tuple([k, integer(number)]),
        tuple([integer(number), a]),
      ]);

      for (const type of ["bag", "duplicate_bag", "set"]) {
        for (const head of [any, tuple([k, any])]) {
          for (const limit of [1, 2, 3, 20]) {
            const table = newTableWith(type, stored);
            const spec = specFor([head]);

            let result = ets_select_3(table, spec, integer(limit));
            let reverse = ets_select_reverse_3(table, spec, integer(limit));

            while (result !== endOfTable && result[1] !== endOfTable) {
              assertBatch(
                reverse,
                Type.listToArray(result[0]),
                result[1].with(3, null),
              );

              result = ets_select_1(result[1]);
              reverse = ets_select_reverse_1(reverse[1]);
            }

            assert.deepStrictEqual(reverse, result);
          }
        }
      }
    });

    it("the end of the table", () => {
      assert.strictEqual(ets_select_reverse_1(endOfTable), endOfTable);
    });

    it("raises ArgumentError if the table can't be read", () => {
      assertBoxedError(
        () => ets_select_reverse_3(tableName, specFor([any]), one),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError for a bad limit", () => {
      for (const type of TABLE_TYPES) {
        assertBoxedError(
          () =>
            ets_select_reverse_3(
              newTableWith(type, objects),
              specFor([any]),
              zero,
            ),
          "ArgumentError",
          buildArgumentErrorMsg(3, "out of range"),
        );
      }
    });

    it("raises ArgumentError for a bad match spec", () => {
      for (const type of TABLE_TYPES) {
        assertBoxedError(
          () => ets_select_reverse_3(newTableWith(type, objects), a, one),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid match specification"),
        );
      }
    });

    it("raises ArgumentError for a term that isn't a continuation", () => {
      for (const term of [a, tuple([newTable()])]) {
        assertBoxedError(
          () => ets_select_reverse_1(term),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid continuation"),
        );
      }
    });

    // Client-only: the test counts what the port reads from the client's table.
    it("reads an ordered set only as far as it needs to", () => {
      const table = newTableWith(
        "ordered_set",
        ["item", "user", "zone"].flatMap((name) =>
          Array.from({length: 10}, (_item, i) =>
            tuple([tuple([atom(name), integer(i)]), a]),
          ),
        ),
      );

      const etsTable = ERTS.etsTables.find(table, "read");
      let readCount = 0;

      etsTable.objectsBefore = function* (isBelow) {
        for (const object of EtsTable.prototype.objectsBefore.call(
          etsTable,
          isBelow,
        )) {
          ++readCount;
          yield object;
        }
      };

      const spec = specFor([tuple([tuple([atom("user"), any]), any])]);

      ets_select_reverse_3(table, spec, three);
      assert.strictEqual(readCount, 3);

      // The first object past the end of the range stops the walk.
      readCount = 0;
      ets_select_reverse_3(table, spec, integer(100));
      assert.strictEqual(readCount, 11);
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace(
        "ets",
        Erlang_Ets,
        "select_reverse",
        [a],
        "_select_continue",
        2,
      );

      assertPortOnceInTrace(
        "ets",
        Erlang_Ets,
        "select_reverse",
        [tableName, nil, one],
        "_select_limit",
        4,
      );
    });
  });

  describe("setopts/2", () => {
    const heirNone = pair("heir", "none");

    function assertInvalidOptions(table, options) {
      assertBoxedError(
        () => ets_setopts(table, options),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options"),
      );
    }

    function heirOption(pid, ...data) {
      return tuple([atom("heir"), pid, ...data]);
    }

    function info(table, item) {
      return ets_info_2(table, atom(item));
    }

    // Starts a process that makes a table, sets the option and waits, and returns {process, table}.
    // The process ends once it's resumed.
    function spawnOwner(option) {
      let table;

      const process = Scheduler.spawn(() => {
        table = newTable();
        ets_setopts(table, option);

        return Scheduler.pause(() => Scheduler.state.stack.pop());
      }, []);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      return {process, table};
    }

    function end(process) {
      Scheduler.resume(process);
      Scheduler.run();
      assert.strictEqual(process.status, "done");
    }

    it("heir with data, without data and none", () => {
      const {process} = runInProcess(() => null);
      const table = newTable();
      const settings = ERTS.etsTables.find(table, "read");
      const data = tuple([integer(1)]);

      assertBoxedTrue(ets_setopts(table, heirOption(process.pid, data)));
      assert.deepStrictEqual(info(table, "heir"), process.pid);
      assert.deepStrictEqual(settings.heir, {pid: process.pid, data});

      // The old data goes too.
      assertBoxedTrue(ets_setopts(table, heirOption(process.pid)));
      assert.deepStrictEqual(info(table, "heir"), process.pid);
      assert.deepStrictEqual(settings.heir, {pid: process.pid, data: null});

      assertBoxedTrue(ets_setopts(table, heirNone));
      assert.deepStrictEqual(info(table, "heir"), atom("none"));
    });

    it("heir that isn't alive replaces the old one with none", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      for (const option of [
        heirOption(process.pid),
        heirOption(process.pid, integer(1)),
      ]) {
        const table = newTable([heirOption(ERTS.INIT_PID)]);

        assertBoxedTrue(ets_setopts(table, option));
        assert.deepStrictEqual(info(table, "heir"), atom("none"));
      }
    });

    it("the heir gets the table when the owner ends, and a message when there's data", () => {
      for (const [option, isMessageSent] of [
        [heirOption(ERTS.INIT_PID), false],
        [heirOption(ERTS.INIT_PID, a), true],
      ]) {
        const {process, table} = spawnOwner(option);
        end(process);

        assert.deepStrictEqual(info(table, "owner"), ERTS.INIT_PID);
        assertBoxedTrue(ets_insert(table, tuple([a])));

        const rootProcess = Scheduler.lookup(ERTS.INIT_PID);

        assert.deepStrictEqual(
          rootProcess.mailbox.toArray(),
          isMessageSent
            ? [tuple([atom("ETS-TRANSFER"), table, process.pid, a])]
            : [],
        );
      }
    });

    it("protection", () => {
      const table = newTable();

      for (const protection of ["private", "public", "protected"]) {
        assertBoxedTrue(ets_setopts(table, pair("protection", protection)));
        assert.deepStrictEqual(info(table, "protection"), atom(protection));
      }
    });

    it("protection changes what another process may do", () => {
      const table = newTable([atom("private")]);
      const object = tuple([a]);

      const insertInProcess = () =>
        runInProcess(() => ets_insert(table, object)).result;

      const lookupInProcess = () =>
        runInProcess(() => ets_lookup(table, a)).result;

      const assertNoAccess = (fun) =>
        runInProcess(() =>
          assertBoxedError(
            fun,
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "the table identifier refers to an ETS table with insufficient access rights",
            ),
          ),
        );

      ets_setopts(table, pair("protection", "public"));
      assertBoxedTrue(insertInProcess());

      ets_setopts(table, pair("protection", "protected"));
      assert.deepStrictEqual(lookupInProcess(), Type.list([object]));
      assertNoAccess(() => ets_insert(table, object));

      ets_setopts(table, pair("protection", "private"));
      assertNoAccess(() => ets_lookup(table, a));
    });

    it("protection doesn't change the tuning settings", () => {
      const on = pair("read_concurrency", "true");
      const table1 = newTable([on]);
      const table2 = newTable([on, atom("private")]);

      ets_setopts(table1, pair("protection", "private"));
      ets_setopts(table2, pair("protection", "public"));

      assertBoxedTrue(info(table1, "read_concurrency"));
      assertBoxedFalse(info(table2, "read_concurrency"));
    });

    it("list of options", () => {
      const protection = pair("protection", "private");

      for (const options of [
        [heirOption(ERTS.INIT_PID), protection],
        [protection, heirOption(ERTS.INIT_PID, integer(1))],
      ]) {
        const table = newTable();

        assertBoxedTrue(ets_setopts(table, Type.list(options)));
        assert.deepStrictEqual(info(table, "heir"), ERTS.INIT_PID);
        assert.deepStrictEqual(info(table, "protection"), atom("private"));
      }
    });

    it("an option that isn't given stays as it was", () => {
      const table = newTable([heirOption(ERTS.INIT_PID), atom("public")]);

      assertBoxedTrue(ets_setopts(table, Type.list()));
      assert.deepStrictEqual(info(table, "heir"), ERTS.INIT_PID);
      assert.deepStrictEqual(info(table, "protection"), atom("public"));

      ets_setopts(table, pair("protection", "private"));
      assert.deepStrictEqual(info(table, "heir"), ERTS.INIT_PID);

      ets_setopts(table, heirNone);
      assert.deepStrictEqual(info(table, "protection"), atom("private"));
    });

    it("named table", () => {
      newTable([namedTable]);

      assertBoxedTrue(ets_setopts(tableName, pair("protection", "public")));
      assert.deepStrictEqual(info(tableName, "protection"), atom("public"));
    });

    it("raises ArgumentError if an option is invalid", () => {
      const reference = ERTS.uniqueReference();
      const remotePid = Type.pid("x", [1, 0, 1]);
      const table = newTable();

      for (const option of [
        tuple([]),
        tuple([atom("heir")]),
        tuple([atom("protection")]),
        tuple([integer(1), integer(2)]),
        pair("abc", "true"),
        tuple([atom("keypos"), integer(1)]),
        pair("heir", "abc"),
        heirOption(reference),
        heirOption(remotePid),
        heirOption(atom("none"), integer(1)),
        heirOption(reference, integer(1)),
        heirOption(remotePid, integer(1)),
        heirOption(ERTS.INIT_PID, integer(1), integer(2)),
        pair("protection", "abc"),
        tuple([atom("protection"), Type.bitstring("public")]),
        tuple([atom("protection"), atom("public"), integer(1)]),
      ]) {
        assertInvalidOptions(table, option);
        assertInvalidOptions(table, Type.list([option]));
      }

      for (const option of [atom("public"), integer(1), Type.list()]) {
        assertInvalidOptions(table, Type.list([option]));
      }
    });

    it("raises ArgumentError if the options aren't a tuple or a proper list", () => {
      const table = newTable();

      for (const options of [
        atom("public"),
        integer(1),
        Type.improperList([heirNone, pair("protection", "public")]),
      ]) {
        assertInvalidOptions(table, options);
      }
    });

    it("raises ArgumentError if an option is repeated", () => {
      const table = newTable();

      for (const options of [
        [heirNone, heirNone],
        [heirNone, heirOption(ERTS.INIT_PID)],
        [heirOption(ERTS.INIT_PID), heirNone],
        [pair("protection", "public"), pair("protection", "public")],
        [pair("protection", "public"), pair("protection", "private")],
      ]) {
        assertInvalidOptions(table, Type.list(options));
      }
    });

    it("changes nothing when an option is invalid", () => {
      const table = newTable();

      assertInvalidOptions(
        table,
        Type.list([
          heirOption(ERTS.INIT_PID),
          pair("protection", "public"),
          atom("abc"),
        ]),
      );

      assert.deepStrictEqual(info(table, "heir"), atom("none"));
      assert.deepStrictEqual(info(table, "protection"), atom("protected"));
    });

    it("raises ArgumentError if the public table is another process's", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));

      for (const options of [
        heirOption(ERTS.INIT_PID),
        pair("protection", "private"),
        Type.list(),
      ]) {
        assertInvalidOptions(table, options);
      }

      assert.deepStrictEqual(info(table, "heir"), atom("none"));
      assert.deepStrictEqual(info(table, "protection"), atom("public"));
    });

    // The options are invalid too, but only the table is reported.
    it("raises ArgumentError if the table can't be written to", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      const {result: protectedTable} = runInProcess(() => newTable());

      const accessMessage =
        "the table identifier refers to an ETS table with insufficient access rights";

      const idMessage =
        "the table identifier does not refer to an existing ETS table";

      for (const [table, message] of [
        [privateTable, accessMessage],
        [protectedTable, accessMessage],
        [tableName, idMessage],
        [deletedTable, idMessage],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_setopts(table, atom("abc")),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("slot/2", () => {
    // The lists of objects in all the slots, from 0 to the end of the table.
    function allSlots(table) {
      const slots = [];
      let result = ets_slot(table, integer(0));

      while (!Interpreter.isStrictlyEqual(result, endOfTable)) {
        slots.push(result);
        // No table here has more slots, so a walk that never ends fails instead of hanging.
        assert.isAtMost(slots.length, 1_000);

        result = ets_slot(table, integer(slots.length));
      }

      return slots;
    }

    it("the slots until the end of the table have every object once", () => {
      for (const type of TABLE_TYPES) {
        for (const count of [1, 100, 1_000]) {
          const table = newTable([atom(type)]);
          const objects = Array.from({length: count}, (_item, i) =>
            tuple([integer(i), a]),
          );
          ets_insert(table, Type.list(objects));

          const slots = allSlots(table);

          if (type === "ordered_set") {
            assert.deepStrictEqual(
              slots,
              objects.map((object) => Type.list([object])),
            );
          } else {
            assert.sameDeepMembers(slots.flatMap(Type.listToArray), objects);
          }
        }
      }
    });

    it("several objects with a key", () => {
      const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));

      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list(objects));

        assert.deepStrictEqual(
          allSlots(table).flatMap(Type.listToArray),
          objects,
        );
      }
    });

    it("empty table", () => {
      for (const type of TABLE_TYPES) {
        const slots = allSlots(newTable([atom(type)]));

        assert.deepStrictEqual(
          slots,
          Array(type === "ordered_set" ? 0 : 256).fill(Type.list()),
        );
      }
    });

    it("table of another process that isn't private", () => {
      for (const protection of ["protected", "public"]) {
        const {result: table} = runInProcess(() =>
          newTable([atom("ordered_set"), atom(protection)]),
        );

        assert.deepStrictEqual(ets_slot(table, integer(0)), endOfTable);
      }
    });

    it("raises ArgumentError if there's no such slot", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([a]));
        const end = allSlots(table).length;

        for (const index of [
          integer(end + 1),
          integer(-1),
          integer(2n ** 70n),
          float(0.0),
          a,
        ]) {
          assertBoxedError(
            () => ets_slot(table, index),
            "ArgumentError",
            buildArgumentErrorMsg(2, "out of range"),
          );
        }
      }
    });

    // The slot is out of range too, but only the table is reported.
    it("raises ArgumentError if the table can't be read", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const {result: privateTable} = runInProcess(() =>
        newTable([atom("private")]),
      );

      for (const [table, message] of [
        [
          privateTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_slot(table, integer(-1)),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  describe("take/2", () => {
    it("returns the objects with the key and deletes them and no others", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        const objects = [3, 1, 2].map((value) => tuple([a, integer(value)]));
        const other = tuple([b, integer(1)]);
        ets_insert(table, Type.list([other, ...objects]));

        const expected = type.endsWith("bag") ? objects : objects.slice(-1);

        assert.deepStrictEqual(ets_take(table, a), Type.list(expected));
        assert.deepStrictEqual(ets_lookup(table, a), Type.list());
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([other]));
      }
    });

    it("missing key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        assert.deepStrictEqual(ets_take(table, a), Type.list());

        ets_insert(table, tuple([b]));
        assert.deepStrictEqual(ets_take(table, a), Type.list());
        assert.deepStrictEqual(ets_lookup(table, b), Type.list([tuple([b])]));
      }
    });

    it("keys that are equal but not strictly equal", () => {
      const object = tuple([integer(1), a]);

      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, object);

        const [taken, left] =
          type === "ordered_set" ? [[object], []] : [[], [object]];

        assert.deepStrictEqual(ets_take(table, float(1.0)), Type.list(taken));
        assert.deepStrictEqual(ets_lookup(table, integer(1)), Type.list(left));
      }
    });

    it("a walk of a fixed table goes on from a taken key", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([atom(type)]);
        ets_insert(table, Type.list([tuple([a]), tuple([b])]));
        ets_safe_fixtable(table, Type.boolean(true));

        const key1 = ets_first(table);
        const key2 = ets_next(table, key1);

        assert.deepStrictEqual(
          ets_take(table, key1),
          Type.list([tuple([key1])]),
        );
        assert.deepStrictEqual(ets_next(table, key1), key2);
      }
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => {
        const newTableId = newTable([atom("public")]);
        ets_insert(newTableId, tuple([a]));

        return newTableId;
      });

      assert.deepStrictEqual(ets_take(table, a), Type.list([tuple([a])]));
      assert.deepStrictEqual(ets_lookup(table, a), Type.list());
    });

    it("raises ArgumentError if the table can't be written", () => {
      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const inaccessibleTables = ["private", "protected"].map(
        (protection) => runInProcess(() => newTable([atom(protection)])).result,
      );

      for (const [table, message] of [
        ...inaccessibleTables.map((table) => [
          table,
          "the table identifier refers to an ETS table with insufficient access rights",
        ]),
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        assertBoxedError(
          () => ets_take(table, a),
          "ArgumentError",
          buildArgumentErrorMsg(1, message),
        );
      }
    });
  });

  // Most cases run with 3 and with 4 args, since the functions differ only for a missing key and for
  // the default.
  describe("update_counter/3 and update_counter/4", () => {
    const [c, x] = ["c", "x"].map((name) => atom(name));

    const counterMessage =
      "the value in the given position, in the object, is not an integer";
    const invalidMessage = "not a valid update operation";
    const keyposMessage = "the position is the same as the key position";
    const positionMessage =
      "the position in the update operation is out of range";

    // The largest integer the BEAM takes
    const maxInteger = 2n ** 4_194_240n - 1n;

    // Boxes the JS numbers and BigInts among the elements.
    const box = (...elements) =>
      tuple(
        elements.map((element) =>
          ["bigint", "number"].includes(typeof element)
            ? integer(element)
            : element,
        ),
      );

    const integers = (...values) =>
      Type.list(values.map((value) => integer(value)));

    const updateCounter = (...args) =>
      Erlang_Ets[`update_counter/${args.length}`](...args);

    it("updates the object with the key and no others", () => {
      const other = box(b, 10, 5, x);

      for (const type of ["ordered_set", "set"]) {
        for (const [updateOp, result, second, third] of [
          [integer(3), integer(13), 13, 5],
          [integer(-30), integer(-20), -20, 5],
          [box(3, 2), integer(7), 10, 7],
          [box(2, 0), integer(10), 10, 5],
          [box(2, 10, 5, 0), integer(0), 0, 5],
          [box(2, 10, 20, 0), integer(20), 20, 5],
          [box(2, 11, 20, 0), integer(0), 0, 5],
          [box(2, -10, 0, 7), integer(0), 0, 5],
          [box(3, -10, 0, 7), integer(7), 10, 7],
          [box(2, 0, -1, 7), integer(7), 7, 5],
          [box(2, 0, 10, 7), integer(10), 10, 5],
          [box(2, 0, 11, 7), integer(10), 10, 5],
          [box(2, 1, 0, 2n ** 70n), integer(2n ** 70n), 2n ** 70n, 5],
          [box(2, 1, 2n ** 70n, 0), integer(11), 11, 5],
          [box(2, 2n ** 53n), integer(2n ** 53n + 10n), 2n ** 53n + 10n, 5],
          [box(2, -(2n ** 64n)), integer(10n - 2n ** 64n), 10n - 2n ** 64n, 5],
          [Type.list(), Type.list(), 10, 5],
          [Type.list([box(3, 1)]), integers(6), 10, 6],
          [Type.list([box(3, 1), box(2, 1, 5, 0)]), integers(6, 0), 0, 6],
          [
            Type.list([box(2, 2n ** 64n), box(2, 1), box(2, -(2n ** 64n))]),
            integers(2n ** 64n + 10n, 2n ** 64n + 11n, 11),
            11,
            5,
          ],
        ]) {
          for (const rest of [[], [box(c, 0)]]) {
            const table = newTable([atom(type)]);
            const object = box(a, 10, 5, x);
            ets_insert(table, Type.list([object, other]));

            assert.deepStrictEqual(
              updateCounter(table, a, updateOp, ...rest),
              result,
            );
            assert.deepStrictEqual(
              ets_lookup(table, a),
              Type.list([box(a, second, third, x)]),
            );
            assert.deepStrictEqual(ets_lookup(table, b), Type.list([other]));

            // The inserted term itself stays as it was.
            assert.deepStrictEqual(object, box(a, 10, 5, x));
          }
        }
      }
    });

    it("missing key with a default, and a keypos other than 1", () => {
      for (const type of ["ordered_set", "set"]) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);

        for (const [updateOp, result, expected] of [
          [integer(1), integer(4), box(1, a, 4)],
          [box(1, 1), integer(2), box(2, a, 3)],
          [
            Type.list([box(1, 1), box(3, 1), box(1, 1)]),
            integers(2, 4, 3),
            box(3, a, 4),
          ],
          [Type.list(), Type.list(), box(1, a, 3)],
        ]) {
          const defaultObject = box(1, x, 3);

          assert.deepStrictEqual(
            updateCounter(table, a, updateOp, defaultObject),
            result,
          );
          assert.deepStrictEqual(ets_take(table, a), Type.list([expected]));

          // The default term itself stays as it was.
          assert.deepStrictEqual(defaultObject, box(1, x, 3));
        }
      }
    });

    it("keys that are equal but not strictly equal", () => {
      const key = float(1.0);

      for (const [type, result, expected] of [
        ["ordered_set", 6, box(1, 6)],
        ["set", 1, box(key, 1)],
      ]) {
        const table = newTable([atom(type)]);
        ets_insert(table, box(1, 5));

        assert.deepStrictEqual(
          updateCounter(table, key, integer(1), box(c, 0)),
          integer(result),
        );
        assert.deepStrictEqual(ets_lookup(table, key), Type.list([expected]));
      }
    });

    it("raises ArgumentError if the key is missing and there's no default", () => {
      const keyMessage = "not a key that exists in the table";

      for (const type of ["ordered_set", "set"]) {
        const table = newTable([atom(type)]);

        for (const [updateOp, ...otherErrors] of [
          [integer(1)],
          [box(1, 1)],
          [x, [3, invalidMessage]],
        ]) {
          assertBoxedError(
            () => updateCounter(table, a, updateOp),
            "ArgumentError",
            buildMultiArgumentErrorMsg([[2, keyMessage], ...otherErrors]),
          );
        }
      }
    });

    it("raises ArgumentError and changes nothing if the update operation is bad", () => {
      const object = box(a, 1, x);
      const defaultObject = box(c, 1, x);

      for (const type of ["ordered_set", "set"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, object);

        for (const [updateOp, message] of [
          [x, invalidMessage],
          [float(1.0), invalidMessage],
          [box(), invalidMessage],
          [box(2), invalidMessage],
          [box(2, 1, 1), invalidMessage],
          [box(2, x), invalidMessage],
          [box(float(2.0), 1), invalidMessage],
          [box(1, x), invalidMessage],
          [box(1, 1, x, 1), invalidMessage],
          [box(1, 1, 1, x), invalidMessage],
          [box(1, 1), keyposMessage],
          [box(0, 1), positionMessage],
          [box(-(2n ** 59n), 1), positionMessage],
          [box(4, 1), positionMessage],
          [box(2n ** 32n + 2n, 1), positionMessage],
          [box(2n ** 59n - 1n, 1), positionMessage],
          [box(2n ** 59n, 1), counterMessage],
          [box(-(2n ** 59n) - 1n, 1), counterMessage],
          [box(3, 1), counterMessage],
          [Type.list([integer(1)]), counterMessage],
          [Type.list([box(2, 1), x]), invalidMessage],
          [Type.list([box(2, 1), box(3, 1), box(1, 1)]), counterMessage],
          [Type.list([box(2, 1), box(1, 1), box(4, 1)]), keyposMessage],
          [Type.list([box(2, 1), box(4, 1), box(1, 1)]), positionMessage],
          [Type.improperList([box(1, 1), integer(0)]), keyposMessage],
        ]) {
          for (const [key, ...rest] of [
            [a],
            [a, defaultObject],
            [b, defaultObject],
          ]) {
            assertBoxedError(
              () => updateCounter(table, key, updateOp, ...rest),
              "ArgumentError",
              buildArgumentErrorMsg(3, message),
            );

            assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
            assert.deepStrictEqual(ets_lookup(table, b), Type.list());
          }
        }
      }
    });

    it("raises ArgumentError without details if the update operation is an improper list of valid ones", () => {
      const table = newTable();
      const object = box(a, 1);
      ets_insert(table, object);

      const improper = Type.improperList([box(2, 1), integer(0)]);

      for (const args of [
        [table, a, improper],
        [table, b, improper],
        [table, a, Type.improperList([box(2, 1), box(2, 1)]), box(c, 1)],
        [table, b, improper, box(c, 1)],
        [table, a, improper, c],
        [tableName, a, improper],
      ]) {
        assertBoxedError(
          () => updateCounter(...args),
          "ArgumentError",
          "argument error",
        );

        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
        assert.deepStrictEqual(ets_lookup(table, b), Type.list());
      }
    });

    it("raises ArgumentError if the default is bad, whether the key is there or not", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, box(1, a));

        for (const [defaultObject, message] of [
          [c, "not a tuple"],
          [box(), "default tuple too small"],
          [box(c), "default tuple too small"],
        ]) {
          for (const key of [a, b]) {
            for (const [updateOp, ...otherErrors] of [
              [box(1, 1)],
              [box(2, 1)],
              [x, [3, invalidMessage]],
            ]) {
              assertBoxedError(
                () => updateCounter(table, key, updateOp, defaultObject),
                "ArgumentError",
                buildMultiArgumentErrorMsg([...otherErrors, [4, message]]),
              );
            }
          }
        }
      }
    });

    // Compares inside isTrue, so a failure doesn't print a million-digit integer.
    it("raises SystemLimitError if the result is past the integer size limit", () => {
      const message = `a system limit has been reached due to ${buildArgumentErrorMsg(3, counterMessage).replace("were found ", "")}`;
      const list = Type.list([box(2, 1), box(3, 1), box(2, 1)]);

      for (const type of ["ordered_set", "set"]) {
        // The operations before the failed one stay, but only in an object that was there.
        for (const [second, ...args] of [
          [1, a, box(3, 1)],
          [1, a, box(3, 1, 5, 0)],
          [2, a, list],
          [2, a, list, box(c, 1, 1)],
          [1, b, list, box(c, 1, maxInteger)],
        ]) {
          const table = newTable([atom(type)]);
          ets_insert(table, box(a, 1, maxInteger));

          assertBoxedError(
            () => updateCounter(table, ...args),
            "SystemLimitError",
            message,
          );

          assert.deepStrictEqual(
            ets_lookup_element_3(table, a, integer(2)),
            integer(second),
          );
          assert.isTrue(
            ets_lookup_element_3(table, a, integer(3)) === maxInteger,
          );
          assertBoxedFalse(ets_member(table, b));
        }
      }
    });

    it("raises ArgumentError if the table is a bag or can't be written", () => {
      const {result: protectedTable} = runInProcess(() =>
        newTable([atom("protected")]),
      );

      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const typeMessage =
        "the table identifier refers to an ETS table of a type not supported by this operation";

      for (const [table, message] of [
        [newTable([atom("bag")]), typeMessage],
        [newTable([atom("duplicate_bag")]), typeMessage],
        [
          protectedTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        for (const [args, ...otherErrors] of [
          [[box(2, 1)]],
          [[x], [3, invalidMessage]],
          [[box(2, 1), box(c, 1)]],
          [[x, box(c, 1)]],
        ]) {
          assertBoxedError(
            () => updateCounter(table, a, ...args),
            "ArgumentError",
            buildMultiArgumentErrorMsg([[1, message], ...otherErrors]),
          );
        }
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      for (const args of [
        [tableName, a, integer(1)],
        [tableName, a, integer(1), tuple([a, integer(1)])],
      ]) {
        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          "update_counter",
          args,
          "_update_counter",
          1,
        );
      }
    });
  });

  // Most cases run with 3 and with 4 args, since the functions differ only for a missing key and for
  // the default.
  describe("update_element/3 and update_element/4", () => {
    const [c, x, y, z] = ["c", "x", "y", "z"].map((name) => atom(name));
    const [one, two, three] = [1, 2, 3].map((value) => integer(value));

    const pair = (position, value) => tuple([integer(position), value]);

    const updateElement = (...args) =>
      Erlang_Ets[`update_element/${args.length}`](...args);

    it("updates the object with the key and no others", () => {
      const other = tuple([b, one, two]);

      for (const type of ["ordered_set", "set"]) {
        for (const [elementSpec, expected] of [
          [pair(2, x), tuple([a, x, two])],
          [Type.list([pair(3, x), pair(2, y)]), tuple([a, y, x])],
          [Type.list([pair(2, x), pair(3, y), pair(2, z)]), tuple([a, z, y])],
          [Type.list(), tuple([a, one, two])],
        ]) {
          for (const rest of [[], [tuple([c])]]) {
            const table = newTable([atom(type)]);
            const object = tuple([a, one, two]);
            ets_insert(table, Type.list([object, other]));

            assertBoxedTrue(updateElement(table, a, elementSpec, ...rest));
            assert.deepStrictEqual(ets_lookup(table, a), Type.list([expected]));
            assert.deepStrictEqual(ets_lookup(table, b), Type.list([other]));

            // The inserted term itself stays as it was.
            assert.deepStrictEqual(object, tuple([a, one, two]));
          }
        }
      }
    });

    it("missing key", () => {
      for (const type of ["ordered_set", "set"]) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);

        // Without a default the element spec isn't checked.
        for (const elementSpec of [
          pair(1, x),
          pair(2, x),
          pair(4, x),
          x,
          Type.improperList([pair(1, x), integer(0)]),
        ]) {
          assertBoxedFalse(updateElement(table, a, elementSpec));
          assert.deepStrictEqual(ets_first(table), endOfTable);
        }

        for (const [elementSpec, expected] of [
          [pair(1, x), tuple([x, a, three])],
          [Type.list([pair(1, x), pair(3, y), pair(1, z)]), tuple([z, a, y])],
          [Type.list(), tuple([one, a, three])],
        ]) {
          const defaultObject = tuple([one, two, three]);

          assertBoxedTrue(updateElement(table, a, elementSpec, defaultObject));
          assert.deepStrictEqual(ets_take(table, a), Type.list([expected]));

          // The default term itself stays as it was.
          assert.deepStrictEqual(defaultObject, tuple([one, two, three]));
        }
      }
    });

    it("keys that are equal but not strictly equal", () => {
      const key = float(1.0);

      for (const [type, isUpdated, expected3, expected4] of [
        ["ordered_set", true, [tuple([one, x])], [tuple([one, y])]],
        ["set", false, [], [tuple([key, y])]],
      ]) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([one, a]));

        assert.deepStrictEqual(
          updateElement(table, key, pair(2, x)),
          Type.boolean(isUpdated),
        );
        assert.deepStrictEqual(ets_lookup(table, key), Type.list(expected3));

        assertBoxedTrue(updateElement(table, key, pair(2, y), tuple([c, b])));
        assert.deepStrictEqual(ets_lookup(table, key), Type.list(expected4));
      }
    });

    it("raises ArgumentError and changes nothing if the element spec is bad", () => {
      const invalidMessage = "is not a valid element specification";
      const keyposMessage = "the position is the same as the key position";
      const positionMessage =
        "the position in the update operation is out of range";

      const object = tuple([a, one]);
      const defaultObject = tuple([c, two]);

      for (const type of ["ordered_set", "set"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, object);

        for (const [elementSpec, message] of [
          [x, invalidMessage],
          [tuple([]), invalidMessage],
          [tuple([two]), invalidMessage],
          [tuple([two, x, y]), invalidMessage],
          [tuple([float(2.0), x]), invalidMessage],
          [pair(-(2n ** 59n) - 1n, x), invalidMessage],
          [Type.list([Type.list([pair(2, x)])]), invalidMessage],
          [pair(2n ** 59n, x), "out of range"],
          [pair(2n ** 70n, x), "out of range"],
          [pair(1, a), keyposMessage],
          [pair(0, x), positionMessage],
          [pair(-(2n ** 59n), x), positionMessage],
          [pair(3, x), positionMessage],
          [pair(2n ** 32n + 2n, x), positionMessage],
          [pair(2n ** 59n - 1n, x), positionMessage],
          [Type.list([pair(2, x), x]), invalidMessage],
          [Type.list([pair(2, x), pair(1, x), pair(3, x)]), keyposMessage],
          [Type.list([pair(2, x), pair(3, x), pair(1, x)]), positionMessage],
          [Type.improperList([pair(1, x), integer(0)]), keyposMessage],
        ]) {
          for (const [key, ...rest] of [
            [a],
            [a, defaultObject],
            [b, defaultObject],
          ]) {
            assertBoxedError(
              () => updateElement(table, key, elementSpec, ...rest),
              "ArgumentError",
              buildArgumentErrorMsg(3, message),
            );

            assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
            assert.deepStrictEqual(ets_lookup(table, b), Type.list());
          }
        }
      }
    });

    it("raises ArgumentError without details if the element spec is an improper list of valid pairs", () => {
      const table = newTable();
      const object = tuple([a, one]);
      ets_insert(table, object);

      const improper = Type.improperList([pair(2, x), integer(0)]);
      const defaultObject = tuple([c, two]);

      for (const args of [
        [table, a, improper],
        [table, a, Type.improperList([pair(2, x), pair(2, y)]), defaultObject],
        [table, b, improper, defaultObject],
        [table, a, improper, c],
        [tableName, a, improper],
      ]) {
        assertBoxedError(
          () => updateElement(...args),
          "ArgumentError",
          "argument error",
        );

        assert.deepStrictEqual(ets_lookup(table, a), Type.list([object]));
        assert.deepStrictEqual(ets_lookup(table, b), Type.list());
      }
    });

    it("raises ArgumentError if the default is bad, whether the key is there or not", () => {
      for (const type of TABLE_TYPES) {
        const table = newTable([
          atom(type),
          tuple([atom("keypos"), integer(2)]),
        ]);
        ets_insert(table, tuple([one, a]));

        for (const [defaultObject, message] of [
          [c, "not a tuple"],
          [tuple([]), "default tuple too small"],
          [tuple([c]), "default tuple too small"],
        ]) {
          for (const key of [a, b]) {
            for (const elementSpec of [pair(1, x), pair(2, x), x]) {
              assertBoxedError(
                () => updateElement(table, key, elementSpec, defaultObject),
                "ArgumentError",
                buildArgumentErrorMsg(4, message),
              );
            }
          }
        }
      }
    });

    it("raises ArgumentError if the table is a bag", () => {
      for (const type of ["bag", "duplicate_bag"]) {
        const table = newTable([atom(type)]);
        ets_insert(table, tuple([a, one]));

        for (const key of [a, b]) {
          for (const [elementSpec, message] of [
            [pair(1, x), "out of range"],
            [pair(2, x), "out of range"],
            [x, "is not a valid element specification"],
          ]) {
            for (const rest of [[], [tuple([c, two])]]) {
              assertBoxedError(
                () => updateElement(table, key, elementSpec, ...rest),
                "ArgumentError",
                buildArgumentErrorMsg(3, message),
              );
            }
          }
        }
      }
    });

    it("raises ArgumentError if the table can't be written", () => {
      const {result: protectedTable} = runInProcess(() =>
        newTable([atom("protected")]),
      );

      const deletedTable = newTable();
      ets_delete_1(deletedTable);

      const specMessage = "is not a valid element specification";
      const defaultObject = tuple([c, two]);

      for (const [table, message] of [
        [
          protectedTable,
          "the table identifier refers to an ETS table with insufficient access rights",
        ],
        [
          tableName,
          "the table identifier does not refer to an existing ETS table",
        ],
        [
          deletedTable,
          "the table identifier does not refer to an existing ETS table",
        ],
        [ERTS.uniqueReference(), "not a valid table identifier"],
        [integer(1), "not an atom or a table identifier"],
      ]) {
        for (const [args, otherErrors] of [
          [[pair(2, x)], []],
          [[x], [[3, specMessage]]],
          [[pair(2, x), defaultObject], [[3, "out of range"]]],
          [[x, defaultObject], [[3, specMessage]]],
          [[x, c], [[4, "not a tuple"]]],
        ]) {
          assertBoxedError(
            () => updateElement(table, a, ...args),
            "ArgumentError",
            buildMultiArgumentErrorMsg([[1, message], ...otherErrors]),
          );
        }
      }
    });

    // Client-only: the port calls a private function, whose frame the BEAM doesn't have.
    it("is in the trace once, above its caller", () => {
      for (const args of [
        [tableName, a, pair(2, x)],
        [tableName, a, pair(2, x), tuple([a, one])],
      ]) {
        assertPortOnceInTrace(
          "ets",
          Erlang_Ets,
          "update_element",
          args,
          "_update_element",
          1,
        );
      }
    });
  });

  describe("whereis/1", () => {
    it("returns the same reference of a named table each time", () => {
      newTable([namedTable]);
      const result = ets_whereis(tableName);

      assert.isTrue(Type.isReference(result));
      assert.deepStrictEqual(ets_whereis(tableName), result);
    });

    it("private table of another process", () => {
      runInProcess(() => newTable([namedTable, atom("private")]));

      assert.isTrue(Type.isReference(ets_whereis(tableName)));
    });

    it("name with no table", () => {
      // An unnamed table doesn't take its name.
      newTable();

      assert.deepStrictEqual(ets_whereis(tableName), atom("undefined"));
    });

    it("name of a deleted table", () => {
      newTable([namedTable]);
      ets_delete_1(tableName);

      assert.deepStrictEqual(ets_whereis(tableName), atom("undefined"));
    });

    it("a new table with the same name has another reference", () => {
      newTable([namedTable]);
      const oldReference = ets_whereis(tableName);
      ets_delete_1(tableName);
      newTable([namedTable]);

      assert.notDeepEqual(ets_whereis(tableName), oldReference);
    });

    it("the reference works as the table's id", () => {
      newTable([namedTable]);
      const reference = ets_whereis(tableName);

      assertBoxedTrue(ets_insert(reference, tuple([a, integer(1)])));

      const objects = Type.list([tuple([a, integer(1)])]);
      assert.deepStrictEqual(ets_lookup(reference, a), objects);
      assert.deepStrictEqual(ets_lookup(tableName, a), objects);

      assertBoxedTrue(ets_delete_1(reference));
      assert.deepStrictEqual(ets_whereis(tableName), atom("undefined"));
    });

    it("the reference of a deleted table is known as one", () => {
      newTable([namedTable]);
      const reference = ets_whereis(tableName);
      ets_delete_1(tableName);

      assertBoxedError(
        () => ets_lookup(reference, a),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the argument isn't an atom", () => {
      for (const name of [
        integer(1),
        Type.bitstring("hologram_ets_test"),
        ERTS.uniqueReference(),
        newTable(),
      ]) {
        assertBoxedError(
          () => ets_whereis(name),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid table name (must be an atom)"),
        );
      }
    });
  });
});
