"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedTrue,
  buildArgumentErrorMsg,
  buildMultiArgumentErrorMsg,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Ets from "../../../assets/js/erlang/ets.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/ets_test.exs
// Always update both together.

describe("Erlang_Ets", () => {
  const ets_new = Erlang_Ets["new/2"];

  const atom = Type.atom;
  const integer = Type.integer;
  const tuple = Type.tuple;

  const namedTable = atom("named_table");
  const tableName = atom("hologram_ets_test");

  function newTable(options = []) {
    return ets_new(tableName, Type.list(options));
  }

  // The write_concurrency option with a fixed number of locks.
  function fixedLocks(count) {
    return tuple([
      atom("write_concurrency"),
      tuple([atom("debug_hash_fixed_number_of_locks"), count]),
    ]);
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

  describe("delete/1", () => {
    const ets_delete = Erlang_Ets["delete/1"];

    it("unnamed table", () => {
      const table = newTable();

      assertBoxedTrue(ets_delete(table));
      assert.strictEqual(ERTS.etsTables.find(table, "read"), "id");
    });

    it("named table, whose name is free again", () => {
      newTable([namedTable]);

      assertBoxedTrue(ets_delete(tableName));
      assert.strictEqual(newTable([namedTable]), tableName);
    });

    it("public table of another process", () => {
      const {result: table} = runInProcess(() => newTable([atom("public")]));

      assertBoxedTrue(ets_delete(table));
      assert.strictEqual(ERTS.etsTables.find(table, "read"), "id");
    });

    it("raises ArgumentError if the table of another process isn't public", () => {
      for (const protection of ["protected", "private"]) {
        const {result: table} = runInProcess(() =>
          newTable([atom(protection)]),
        );

        assertBoxedError(
          () => ets_delete(table),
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
        () => ets_delete(tableName),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the table was already deleted", () => {
      const table = newTable();
      ets_delete(table);

      assertBoxedError(
        () => ets_delete(table),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the table identifier does not refer to an existing ETS table",
        ),
      );
    });

    it("raises ArgumentError if the reference isn't a table's", () => {
      assertBoxedError(
        () => ets_delete(ERTS.uniqueReference()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid table identifier"),
      );
    });

    it("raises ArgumentError if the argument is neither an atom nor a reference", () => {
      assertBoxedError(
        () => ets_delete(integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom or a table identifier"),
      );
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
});
