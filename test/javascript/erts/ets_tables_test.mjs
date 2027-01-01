"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import {setFlagsFromString} from "node:v8";
import {runInNewContext} from "node:vm";

import ERTS from "../../../assets/js/erts.mjs";
import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import EtsTable from "../../../assets/js/erts/ets_table.mjs";
import EtsTables from "../../../assets/js/erts/ets_tables.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NodeTable from "../../../assets/js/erts/node_table.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";
import {UNICODE_LITERALS} from "../support/unicode_runs.mjs";

defineRuntimeGlobals();

ERTS.unicodeLiterals = UNICODE_LITERALS;

const elixirConfig = Type.atom("elixir_config");
const logger = Type.atom("logger");
const myTable = Type.atom("my_table");

const time = {
  monotonic: Type.integer(1),
  timestamp: Type.tuple([Type.integer(0), Type.integer(0), Type.integer(1)]),
};

const DEFAULT_OPTIONS = {
  hasDecentralizedCounters: false,
  hasReadConcurrency: false,
  heir: null,
  isCompressed: false,
  isNamed: false,
  keypos: 1,
  name: myTable,
  protection: "protected",
  type: "set",
  writeConcurrency: false,
};

// An equal reference that is another object, as a decoder builds it before canonicalReference().
function copyReference(ref) {
  return Type.reference(ref.node, ref.creation, ref.idWords.slice());
}

function create(options = {}) {
  return EtsTables.create({...DEFAULT_OPTIONS, ...options});
}

function createNamed(options = {}) {
  return create({isNamed: true, ...options});
}

// Collects the garbage. A WeakRef keeps its target until the current job ends, hence the wait.
async function collectGarbage() {
  await new Promise((resolve) => setTimeout(resolve, 0));

  setFlagsFromString("--expose-gc");
  runInNewContext("gc")();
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

// The text of each object, sorted, since a set has no order of its own, and with the keys of maps sorted
// too.
function sortedObjects(table) {
  const opts = Type.keywordList([
    [
      Type.atom("custom_options"),
      Type.keywordList([[Type.atom("sort_maps"), Type.boolean(true)]]),
    ],
  ]);

  return table
    .allObjects()
    .map((object) => Interpreter.inspect(object, opts))
    .sort();
}

describe("EtsTables", () => {
  beforeEach(() => {
    Scheduler.reset();
    EtsTables.reset();
    ERTS.scheduler = Scheduler;
  });

  afterEach(() => {
    Scheduler.reset();
    EtsTables.reset();
    ERTS.scheduler = null;
  });

  it("is available as ERTS.etsTables", () => {
    assert.strictEqual(ERTS.etsTables, EtsTables);
  });

  describe("all()", () => {
    it("no tables", () => {
      assert.deepStrictEqual(EtsTables.all(), []);
    });

    it("the ids of all tables, in the order they were made", () => {
      const table1 = create();
      const {result: table2} = runInProcess(() =>
        create({protection: "private"}),
      );
      const table3 = createNamed();
      const deletedTable = create();
      EtsTables.delete(deletedTable);
      const table4 = create();

      assert.deepStrictEqual(EtsTables.all(), [
        table1.reference,
        table2.reference,
        myTable,
        table4.reference,
      ]);

      // A rename doesn't change a table's place.
      const newName = Type.atom("new_name");
      EtsTables.rename(table3, newName);
      assert.strictEqual(EtsTables.all()[2], newName);
    });
  });

  describe("canonicalReference()", () => {
    it("a copy of a table's reference", () => {
      const table = create();

      assert.strictEqual(
        EtsTables.canonicalReference(copyReference(table.id)),
        table.id,
      );
    });

    it("a copy of a named table's reference", () => {
      const table = createNamed();

      assert.strictEqual(
        EtsTables.canonicalReference(copyReference(table.reference)),
        table.reference,
      );
    });

    it("a copy of a deleted table's reference, while the original is held", async () => {
      const ref = create().id;
      EtsTables.delete(EtsTables.find(ref, "write"));

      await collectGarbage();

      assert.strictEqual(EtsTables.canonicalReference(copyReference(ref)), ref);
    });

    it("keeps a deleted table's reference known while only the result is held", async () => {
      // In a function of its own, so no local variable here holds the table.
      const ref = (() => {
        const table = create();
        const result = EtsTables.canonicalReference(copyReference(table.id));
        EtsTables.delete(table);

        return result;
      })();

      await collectGarbage();

      assert.strictEqual(EtsTables.find(ref, "read"), "id");
    });

    it("a copy of a deleted table's reference, once the original is gone", async () => {
      // In a function of its own, so no local variable here holds the table.
      const copy = (() => {
        const table = create();
        EtsTables.delete(table);

        return copyReference(table.id);
      })();

      await collectGarbage();

      assert.strictEqual(EtsTables.canonicalReference(copy), copy);
    });

    it("a reference that never was a table's", () => {
      const ref = ERTS.uniqueReference();
      assert.strictEqual(EtsTables.canonicalReference(ref), ref);

      const table = create();
      assert.strictEqual(EtsTables.canonicalReference(ref), ref);

      EtsTables.delete(table);
      assert.strictEqual(EtsTables.canonicalReference(ref), ref);
    });

    it("a reference of another node, which isn't added to the node table", () => {
      NodeTable.reset();
      create();

      const ref = Type.reference("my_node@my_host", 1, [3, 2, 1]);

      assert.strictEqual(EtsTables.canonicalReference(ref), ref);
      assert.isNull(NodeTable.getNodeAndCreation(1));
    });
  });

  describe("count()", () => {
    it("the tables of every process, until they are deleted", () => {
      assert.strictEqual(EtsTables.count(), 0);

      const table = create();
      createNamed();
      runInProcess(() => create({protection: "private"}));
      assert.strictEqual(EtsTables.count(), 3);

      EtsTables.delete(table);
      assert.strictEqual(EtsTables.count(), 2);
    });

    it("elixir_config once it's made", () => {
      assert.strictEqual(EtsTables.count(), 0);

      EtsTables.whereis(elixirConfig);
      assert.strictEqual(EtsTables.count(), 1);
    });
  });

  describe("create()", () => {
    it("named table", () => {
      const table = createNamed({
        keypos: 2,
        protection: "private",
        type: "bag",
      });

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(table.id, myTable);
      assert.isTrue(Type.isReference(table.reference));
      assert.isTrue(table.isNamed);
      assert.strictEqual(table.keypos, 2);
      assert.strictEqual(table.protection, "private");
      assert.isNull(table.heir);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(table.type, "bag");
    });

    it("unnamed tables, each with its own reference", () => {
      const table1 = create();
      const table2 = create();

      assert.isFalse(table1.isNamed);
      assert.isTrue(Type.isReference(table1.id));
      assert.isTrue(Type.isReference(table2.id));

      assert.strictEqual(EtsTables.find(table1.id, "read"), table1);
      assert.strictEqual(EtsTables.find(table2.id, "read"), table2);
    });

    it("returns null when the name is taken, and keeps the table that has it", () => {
      const table = createNamed();

      assert.isNull(createNamed({type: "bag"}));
      assert.strictEqual(EtsTables.find(myTable, "read"), table);
    });

    it("returns null when another process's table has the name", () => {
      runInProcess(() => createNamed());

      assert.isNull(createNamed());
    });

    it("doesn't take the name for an unnamed table", () => {
      create();

      assert.strictEqual(EtsTables.find(myTable, "read"), "id");
      assert.isNotNull(createNamed());
    });

    it("the owner is the process that makes the table", () => {
      const {process, result: table} = runInProcess(() => create());

      assert.strictEqual(table.owner, process.pid);
      assert.strictEqual(create().owner, ERTS.INIT_PID);
    });

    it("in a web worker, keeps its root process as the heir, and not the page's", () => {
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        Scheduler.reset();
        const heir = {pid: Scheduler.rootProcess().pid, data: null};
        const pageHeir = {pid: ERTS.INIT_PID, data: null};

        assert.deepStrictEqual(create({heir}).heir, heir);
        assert.isNull(create({heir: pageHeir}).heir);
      } finally {
        Scheduler.reset();
        ERTS.threads = null;
        Threads.reset();
      }
    });

    it("keeps an heir that is alive", () => {
      const {process} = runInProcess(() => null);
      const heir1 = {pid: process.pid, data: Type.integer(1)};
      const heir2 = {pid: ERTS.INIT_PID, data: null};

      assert.deepStrictEqual(create({heir: heir1}).heir, heir1);
      assert.deepStrictEqual(create({heir: heir2}).heir, heir2);
    });

    it("stores an heir that isn't alive as none", () => {
      const heir = {pid: Scheduler.pidFor(123), data: null};

      assert.isNull(create({heir}).heir);
    });
  });

  describe("delete()", () => {
    it("frees the name", () => {
      EtsTables.delete(createNamed());
      assert.strictEqual(EtsTables.find(myTable, "read"), "id");

      const table = createNamed();
      assert.strictEqual(EtsTables.find(myTable, "read"), table);
    });

    it("keeps the reference of a named table known as a deleted one", () => {
      const table = createNamed();
      EtsTables.delete(table);

      assert.strictEqual(EtsTables.find(table.reference, "read"), "id");

      // A new table with the same name has a reference of its own.
      createNamed();
      assert.strictEqual(EtsTables.find(table.reference, "read"), "id");
    });

    it("keeps the owner's other tables", () => {
      const table1 = create();
      const table2 = create();
      const table3 = createNamed();

      EtsTables.delete(table1);

      assert.strictEqual(EtsTables.find(table1.id, "read"), "id");
      assert.strictEqual(EtsTables.find(table2.id, "read"), table2);
      assert.strictEqual(EtsTables.find(myTable, "read"), table3);
    });

    it("drops the owner with its last table", () => {
      const table1 = create();
      const table2 = createNamed();

      EtsTables.delete(table1);
      assert.deepStrictEqual([...EtsTables.owned.keys()], [ERTS.INIT_PID]);

      EtsTables.delete(table2);
      assert.strictEqual(EtsTables.owned.size, 0);
    });

    it("forgets the reference once it's collected", async () => {
      // In a function of its own, so no local variable here holds the table.
      (() => EtsTables.delete(create()))();
      assert.strictEqual(EtsTables.deletedIds.size, 1);

      // The cleanup runs in a later task than the collection.
      for (let i = 0; i < 20 && EtsTables.deletedIds.size > 0; ++i) {
        await collectGarbage();
      }

      assert.strictEqual(EtsTables.deletedIds.size, 0);
    });

    it("takes the table out of the fixed ones of each process", () => {
      const table = create();
      const otherTable = create();
      EtsTables.fix(table, time);
      EtsTables.fix(otherTable, time);
      runInProcess(() => EtsTables.fix(table, time));

      EtsTables.delete(table);

      assert.deepStrictEqual(
        [...EtsTables.fixed],
        [[ERTS.INIT_PID, new Set([otherTable])]],
      );
    });

    it("a table of another process", () => {
      const {result: table} = runInProcess(() => create());
      EtsTables.delete(table);

      assert.strictEqual(EtsTables.find(table.id, "read"), "id");
    });
  });

  describe("elixir_config", () => {
    const newName = Type.atom("new_name");

    const expectedObjects = [
      "{:argv, []}",
      "{:at_exit, []}",
      "{:debug_info, true}",
      "{:docs, true}",
      "{:ignore_already_consolidated, false}",
      "{:ignore_module_conflict, false}",
      "{:infer_signatures, [:elixir]}",
      "{:module_definition, :compiled}",
      "{:no_halt, false}",
      "{:no_warn_undefined, []}",
      "{:on_undefined_variable, :raise}",
      "{:parser_options, [columns: true]}",
      "{:relative_paths, true}",
      "{:tracers, []}",
      '{{:uri, "ftp"}, 21}',
      '{{:uri, "http"}, 80}',
      '{{:uri, "https"}, 443}',
      '{{:uri, "ldap"}, 389}',
      '{{:uri, "sftp"}, 22}',
      '{{:uri, "tftp"}, 69}',
      '{{:uri, "ws"}, 80}',
      '{{:uri, "wss"}, 443}',
    ];

    it("find() gives it, with its settings and objects", () => {
      const table = EtsTables.find(elixirConfig, "read");

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(EtsTables.find(elixirConfig, "write"), table);
      assert.strictEqual(EtsTables.find(table.reference, "read"), table);

      assert.deepStrictEqual(table.id, elixirConfig);
      assert.isTrue(table.isNamed);
      assert.strictEqual(table.keypos, 1);
      assert.strictEqual(table.protection, "public");
      assert.isTrue(table.hasReadConcurrency);
      assert.isFalse(table.writeConcurrency);
      assert.isFalse(table.hasDecentralizedCounters);
      assert.isFalse(table.isCompressed);
      assert.isNull(table.heir);
      assert.strictEqual(table.owner, ERTS.INIT_PID);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(table.type, "set");

      assert.deepStrictEqual(sortedObjects(table), expectedObjects);
    });

    it("find() for writing gives it when nothing asked for it before", () => {
      assert.instanceOf(EtsTables.find(elixirConfig, "write"), EtsTable);
    });

    it("whereis() gives it", () => {
      const table = EtsTables.whereis(elixirConfig);

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(EtsTables.find(elixirConfig, "read"), table);
    });

    it("the root process owns it when a spawned one asks first", () => {
      let table;

      const process = Scheduler.spawn(() => {
        table = EtsTables.find(elixirConfig, "write");
        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.isNull(Scheduler.lookup(process.pid));
      assert.strictEqual(table.owner, ERTS.INIT_PID);
      assert.strictEqual(EtsTables.find(elixirConfig, "read"), table);
    });

    it("the worker's root process owns it in a web worker", () => {
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        const {result: table} = runInProcess(() =>
          EtsTables.find(elixirConfig, "write"),
        );

        const rootPid = Scheduler.rootProcess().pid;

        assert.strictEqual(table.owner, rootPid);
        assert.notDeepEqual(rootPid, ERTS.INIT_PID);
      } finally {
        Scheduler.reset();
        ERTS.threads = null;
        Threads.reset();
      }
    });

    it("in a build without the scheduler", () => {
      ERTS.scheduler = null;
      const table = EtsTables.find(elixirConfig, "write");

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(table.owner, ERTS.INIT_PID);
    });

    it("create() can't take its name", () => {
      assert.isNull(createNamed({name: elixirConfig}));
    });

    it("rename() can't take its name", () => {
      const table = createNamed();

      assert.isFalse(EtsTables.rename(table, elixirConfig));
      assert.strictEqual(EtsTables.whereis(myTable), table);
    });

    it("doesn't come back after delete()", () => {
      EtsTables.delete(EtsTables.whereis(elixirConfig));

      assert.isNull(EtsTables.whereis(elixirConfig));
      assert.strictEqual(EtsTables.find(elixirConfig, "read"), "id");
      assert.isNotNull(createNamed({name: elixirConfig}));
    });

    it("doesn't come back under its old name after rename()", () => {
      const table = EtsTables.whereis(elixirConfig);

      assert.isTrue(EtsTables.rename(table, newName));
      assert.isNull(EtsTables.whereis(elixirConfig));
      assert.strictEqual(EtsTables.whereis(newName), table);
    });

    it("comes back with its first objects after reset()", () => {
      const table = EtsTables.whereis(elixirConfig);
      table.insert(Type.tuple([Type.atom("docs"), Type.boolean(false)]));
      table.insert(Type.tuple([Type.atom("other"), Type.integer(1)]));

      EtsTables.reset();
      const newTable = EtsTables.whereis(elixirConfig);

      assert.notStrictEqual(newTable, table);
      assert.deepStrictEqual(sortedObjects(newTable), expectedObjects);
    });

    it("all() has it only once something asked for it", () => {
      assert.deepStrictEqual(EtsTables.all(), []);

      EtsTables.whereis(elixirConfig);
      assert.deepStrictEqual(EtsTables.all(), [elixirConfig]);
    });
  });

  describe("find()", () => {
    it("by name", () => {
      const table = createNamed();

      assert.strictEqual(EtsTables.find(Type.atom("my_table"), "read"), table);
    });

    it("by reference and by an equal copy of it", () => {
      const table = create();

      assert.strictEqual(EtsTables.find(table.id, "read"), table);
      assert.strictEqual(
        EtsTables.find(copyReference(table.id), "read"),
        table,
      );
    });

    it("a named table by reference and by an equal copy of it", () => {
      const table = createNamed();

      assert.strictEqual(EtsTables.find(table.reference, "read"), table);
      assert.strictEqual(
        EtsTables.find(copyReference(table.reference), "read"),
        table,
      );
    });

    it("an atom that names no table", () => {
      assert.strictEqual(EtsTables.find(myTable, "read"), "id");
    });

    it("a reference that never was a table's", () => {
      create();

      assert.strictEqual(
        EtsTables.find(ERTS.uniqueReference(), "read"),
        "type",
      );
    });

    it("a term that is neither an atom nor a reference", () => {
      createNamed();

      for (const id of [
        Type.integer(1),
        Type.bitstring("my_table"),
        Type.tuple([myTable]),
        ERTS.INIT_PID,
      ]) {
        assert.strictEqual(EtsTables.find(id, "read"), "type");
      }
    });

    it("a deleted table's reference and an equal copy of it, while the original is held", async () => {
      const table = create();
      const copy = copyReference(table.id);
      EtsTables.delete(table);

      await collectGarbage();

      assert.strictEqual(EtsTables.find(copy, "read"), "id");
      assert.strictEqual(EtsTables.find(table.id, "read"), "id");
    });

    it("a copy of a deleted table's reference that isn't the original object, once the original is gone", async () => {
      // In a function of its own, so no local variable here holds the table.
      const copy = (() => {
        const table = create();
        EtsTables.delete(table);

        return copyReference(table.id);
      })();

      await collectGarbage();

      assert.strictEqual(EtsTables.find(copy, "read"), "type");
    });

    it("the owner has access with each protection", () => {
      for (const protection of ["public", "protected", "private"]) {
        const table = create({protection});

        assert.strictEqual(EtsTables.find(table.id, "read"), table);
        assert.strictEqual(EtsTables.find(table.id, "write"), table);

        runInProcess(() => {
          const ownTable = create({protection});

          assert.strictEqual(EtsTables.find(ownTable.id, "read"), ownTable);
          assert.strictEqual(EtsTables.find(ownTable.id, "write"), ownTable);
        });
      }
    });

    it("another process has the access the protection gives", () => {
      const publicTable = create({protection: "public"});
      const protectedTable = create({protection: "protected"});
      const privateTable = createNamed({protection: "private"});

      const {result} = runInProcess(() =>
        [publicTable, protectedTable, privateTable].map((table) => [
          EtsTables.find(table.id, "info"),
          EtsTables.find(table.id, "read"),
          EtsTables.find(table.id, "write"),
        ]),
      );

      assert.strictEqual(result[0][0], publicTable);
      assert.strictEqual(result[0][1], publicTable);
      assert.strictEqual(result[0][2], publicTable);
      assert.strictEqual(result[1][0], protectedTable);
      assert.strictEqual(result[1][1], protectedTable);
      assert.strictEqual(result[1][2], "access");
      assert.strictEqual(result[2][0], privateTable);
      assert.strictEqual(result[2][1], "access");
      assert.strictEqual(result[2][2], "access");
    });

    it("the root process has no access to a private table of a spawned one", () => {
      const {result: table} = runInProcess(() =>
        create({protection: "private"}),
      );

      assert.strictEqual(EtsTables.find(table.id, "read"), "access");
    });
  });

  describe("fix(), unfix() and releaseFixedBy()", () => {
    it("count the fixations of each process", () => {
      const table = create();
      EtsTables.fix(table, time);
      EtsTables.fix(table, time);

      const {process} = runInProcess(() => EtsTables.fix(table, time));

      assert.deepStrictEqual(
        [...table.fixations],
        [
          [ERTS.INIT_PID, 2],
          [process.pid, 1],
        ],
      );

      EtsTables.unfix(table);
      assert.strictEqual(table.fixations.get(ERTS.INIT_PID), 1);
      assert.isTrue(EtsTables.fixed.get(ERTS.INIT_PID).has(table));

      EtsTables.unfix(table);
      EtsTables.unfix(table);
      assert.deepStrictEqual([...table.fixations], [[process.pid, 1]]);
      assert.deepStrictEqual([...EtsTables.fixed.keys()], [process.pid]);
      assert.isNotNull(table.deletedKeys);

      EtsTables.releaseFixedBy(process.pid);
      assert.strictEqual(table.fixations.size, 0);
      assert.strictEqual(EtsTables.fixed.size, 0);
      assert.isNull(table.deletedKeys);
    });

    it("the table keeps the time it was first fixed", () => {
      const table = create();
      EtsTables.fix(table, time);
      runInProcess(() => EtsTables.fix(table, {...time}));

      assert.strictEqual(table.fixedAt, time);
    });

    it("an ordered set keeps no deleted keys", () => {
      const table = create({type: "ordered_set"});
      EtsTables.fix(table, time);

      assert.strictEqual(table.fixations.size, 1);
      assert.isNull(table.deletedKeys);
    });
  });

  describe("giveAway()", () => {
    it("moves the table to the new owner's tables", () => {
      const table = create();
      const otherTable = create();
      const {process, result: ownTable} = runInProcess(() => create());

      EtsTables.giveAway(table, process, null);

      assert.strictEqual(table.owner, process.pid);

      assert.deepStrictEqual(
        [...EtsTables.owned],
        [
          [ERTS.INIT_PID, new Set([otherTable])],
          [process.pid, new Set([ownTable, table])],
        ],
      );
    });

    it("sends a message only when there's data", () => {
      const {process} = runInProcess(() => null);
      const table = createNamed();
      const data = Type.integer(1);

      EtsTables.giveAway(table, process, null);
      assert.strictEqual(process.mailbox.length, 0);

      const rootProcess = Scheduler.lookup(ERTS.INIT_PID);
      EtsTables.giveAway(table, rootProcess, data);

      assert.deepStrictEqual(rootProcess.mailbox.toArray(), [
        Type.tuple([Type.atom("ETS-TRANSFER"), myTable, process.pid, data]),
      ]);
    });
  });

  describe("isOwned()", () => {
    it("only for the process that owns the table", () => {
      const rootTable = create({protection: "public"});

      const {result} = runInProcess(() => [
        EtsTables.isOwned(rootTable),
        EtsTables.isOwned(create()),
      ]);

      assert.isTrue(EtsTables.isOwned(rootTable));
      assert.deepStrictEqual(result, [false, true]);
    });
  });

  describe("livePid()", () => {
    it("the process's own PID object, also for a copy", () => {
      const {process} = runInProcess(() => null);
      const {node, segments} = process.pid;
      const copy = Type.pid(node, segments.slice());

      assert.strictEqual(EtsTables.livePid(process.pid), process.pid);
      assert.strictEqual(EtsTables.livePid(copy), process.pid);
      assert.strictEqual(EtsTables.livePid(ERTS.INIT_PID), ERTS.INIT_PID);
    });

    it("null for a process that isn't alive or is of another node or page load", () => {
      const {node, segments} = ERTS.INIT_PID;
      const [id, serial, creation] = segments;

      for (const pid of [
        Scheduler.pidFor(123),
        Type.pid("my_node@my_host", segments),
        Type.pid(node, [id, serial, creation + 1]),
      ]) {
        assert.isNull(EtsTables.livePid(pid));
      }
    });

    it("null for a term that isn't a PID", () => {
      assert.isNull(EtsTables.livePid(myTable));
      assert.isNull(EtsTables.livePid(ERTS.uniqueReference()));
    });
  });

  describe("logger", () => {
    const handlerLevelKey = Type.tuple([
      Type.atom("logger_config"),
      Type.tuple([Type.atom("$handler_config$"), Type.atom("default")]),
    ]);

    let config;

    const handlerLevel = () =>
      Erlang_Persistent_Term["get/2"](handlerLevelKey, Type.nil());

    const expectedObjects = (level) => [
      '{:"$primary_config$", %{' +
        [
          "filter_default: :log",
          "filters: [" +
            "logger_translator: {&:hologram_logger.translate/2, " +
            "%{otp: true, sasl: false, translators: [{Logger.Translator, :translate}]}}, " +
            "logger_process_level: {&:hologram_logger.process_level/2, []}]",
          "handlers: [:default]",
          `level: :${level}`,
          "metadata: %{}",
        ].join(", ") +
        "}}",
      '{:"$proxy_config$", %{' +
        [
          "burst_limit_enable: false",
          "burst_limit_max_count: 500",
          "burst_limit_window_time: 1000",
          "drop_mode_qlen: 1000",
          "flush_qlen: 5000",
          "overload_kill_enable: false",
          "overload_kill_mem_size: 3000000",
          "overload_kill_qlen: 20000",
          "overload_kill_restart_after: 5000",
          "sync_mode_qlen: 500",
        ].join(", ") +
        "}}",
      '{{:"$handler_config$", :default}, %{' +
        [
          "filter_default: :log",
          "filters: []",
          "formatter: {:hologram_logger, %{}}",
          "id: :default",
          "level: :all",
          "module: :hologram_logger",
        ].join(", ") +
        "}}",
    ];

    beforeEach(() => {
      config = globalThis.Hologram.config;
      Erlang_Persistent_Term["erase/1"](handlerLevelKey);
    });

    afterEach(() => {
      globalThis.Hologram.config = config;
      Erlang_Persistent_Term["erase/1"](handlerLevelKey);
    });

    it("find() gives it, with its settings", () => {
      const table = EtsTables.find(logger, "read");

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(EtsTables.find(logger, "write"), table);
      assert.strictEqual(EtsTables.find(table.reference, "read"), table);

      assert.strictEqual(table.id, logger);
      assert.isTrue(table.isNamed);
      assert.strictEqual(table.keypos, 1);
      assert.strictEqual(table.protection, "public");
      assert.isTrue(table.hasReadConcurrency);
      assert.isTrue(table.writeConcurrency);
      assert.isFalse(table.hasDecentralizedCounters);
      assert.isFalse(table.isCompressed);
      assert.isNull(table.heir);
      assert.strictEqual(table.owner, ERTS.INIT_PID);

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.strictEqual(table.type, "set");
    });

    it("has the app's log level", () => {
      for (const level of ["debug", "warning"]) {
        EtsTables.reset();
        globalThis.Hologram.config = {logLevel: level};

        assert.deepStrictEqual(
          sortedObjects(EtsTables.whereis(logger)),
          expectedObjects(level),
        );
      }
    });

    it("sets the level of the default handler with the table", () => {
      EtsTables.whereis(myTable);
      assert.deepStrictEqual(handlerLevel(), Type.nil());

      EtsTables.whereis(logger);
      assert.deepStrictEqual(handlerLevel(), Type.integer(10));
    });

    it("sets the level of the default handler over the one logger_config:delete/2 leaves", () => {
      Erlang_Persistent_Term["put/2"](handlerLevelKey, Type.atom("undefined"));
      EtsTables.whereis(logger);

      assert.deepStrictEqual(handlerLevel(), Type.integer(10));
    });

    it("the root process owns it when a spawned one asks first", () => {
      const {result: table} = runInProcess(() =>
        EtsTables.find(logger, "write"),
      );

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(table.owner, ERTS.INIT_PID);
    });

    it("the worker's root process owns it in a web worker", () => {
      ERTS.threads = Threads;
      Threads.ownSlot = 2;

      try {
        const {result: table} = runInProcess(() =>
          EtsTables.find(logger, "write"),
        );

        const rootPid = Scheduler.rootProcess().pid;

        assert.strictEqual(table.owner, rootPid);
        assert.notDeepEqual(rootPid, ERTS.INIT_PID);
      } finally {
        Scheduler.reset();
        ERTS.threads = null;
        Threads.reset();
      }
    });

    it("in a build without the scheduler", () => {
      ERTS.scheduler = null;
      const table = EtsTables.find(logger, "write");

      assert.instanceOf(table, EtsTable);
      assert.strictEqual(table.owner, ERTS.INIT_PID);
    });

    it("create() can't take its name", () => {
      assert.isNull(createNamed({name: logger}));
    });

    it("rename() can't take its name", () => {
      assert.isFalse(EtsTables.rename(createNamed(), logger));
    });

    it("doesn't come back after delete()", () => {
      EtsTables.delete(EtsTables.whereis(logger));

      assert.isNull(EtsTables.whereis(logger));
    });

    it("comes back with its first objects after reset()", () => {
      globalThis.Hologram.config = {logLevel: "debug"};

      const table = EtsTables.whereis(logger);
      table.delete(Type.atom("$primary_config$"));

      EtsTables.reset();

      assert.deepStrictEqual(
        sortedObjects(EtsTables.whereis(logger)),
        expectedObjects("debug"),
      );
    });

    it("is made apart from elixir_config", () => {
      EtsTables.whereis(logger);
      assert.deepStrictEqual(EtsTables.all(), [logger]);

      EtsTables.whereis(elixirConfig);
      assert.deepStrictEqual(EtsTables.all(), [logger, elixirConfig]);
    });
  });

  describe("rename()", () => {
    const newName = Type.atom("new_name");

    it("named table", () => {
      const table = createNamed();
      const reference = table.reference;

      assert.isTrue(EtsTables.rename(table, newName));

      assert.strictEqual(table.id, newName);
      assert.strictEqual(table.reference, reference);
      assert.strictEqual(EtsTables.whereis(newName), table);
      assert.isNull(EtsTables.whereis(myTable));
    });

    it("unnamed table, whatever the name is", () => {
      const namedTable = createNamed();
      const table = create({name: newName});

      assert.isTrue(EtsTables.rename(table, myTable));

      assert.strictEqual(table.name, myTable);
      assert.strictEqual(table.id, table.reference);
      assert.strictEqual(EtsTables.whereis(myTable), namedTable);
    });

    it("returns false when the name is taken, also by the table itself", () => {
      const table = createNamed();
      const otherTable = createNamed({name: newName});

      assert.isFalse(EtsTables.rename(table, newName));
      assert.isFalse(EtsTables.rename(table, myTable));

      assert.strictEqual(table.name, myTable);
      assert.strictEqual(EtsTables.whereis(myTable), table);
      assert.strictEqual(EtsTables.whereis(newName), otherTable);
    });
  });

  it("reset()", () => {
    const deletedTable = create();
    EtsTables.delete(deletedTable);

    const unnamedTable = create();
    const namedTable = createNamed();
    EtsTables.fix(namedTable, time);

    EtsTables.reset();

    assert.strictEqual(EtsTables.fixed.size, 0);
    assert.strictEqual(EtsTables.owned.size, 0);
    assert.strictEqual(EtsTables.find(deletedTable.id, "read"), "type");
    assert.strictEqual(EtsTables.find(unnamedTable.id, "read"), "type");
    assert.strictEqual(EtsTables.find(namedTable.reference, "read"), "type");
    assert.strictEqual(EtsTables.find(myTable, "read"), "id");
    assert.isNotNull(createNamed());
  });

  describe("setHeir()", () => {
    it("replaces the whole setting", () => {
      const {process} = runInProcess(() => null);
      const heir1 = {pid: process.pid, data: Type.integer(1)};
      const heir2 = {pid: ERTS.INIT_PID, data: null};
      const table = create();

      EtsTables.setHeir(table, heir1);
      assert.deepStrictEqual(table.heir, heir1);

      EtsTables.setHeir(table, heir2);
      assert.deepStrictEqual(table.heir, heir2);

      EtsTables.setHeir(table, null);
      assert.isNull(table.heir);
    });

    it("stores an heir that isn't alive as none", () => {
      const table = create({heir: {pid: ERTS.INIT_PID, data: null}});
      EtsTables.setHeir(table, {pid: Scheduler.pidFor(123), data: null});

      assert.isNull(table.heir);
    });
  });

  describe("whereis()", () => {
    it("a named table", () => {
      const table = createNamed();
      assert.strictEqual(EtsTables.whereis(Type.atom("my_table")), table);
    });

    it("a private table of another process", () => {
      const {result: table} = runInProcess(() =>
        createNamed({protection: "private"}),
      );

      assert.strictEqual(EtsTables.whereis(myTable), table);
    });

    it("a name with no table", () => {
      // An unnamed table doesn't take its name.
      create();
      assert.isNull(EtsTables.whereis(myTable));

      EtsTables.delete(createNamed());
      assert.isNull(EtsTables.whereis(myTable));
    });
  });

  describe("in a build without the scheduler", () => {
    beforeEach(() => {
      ERTS.scheduler = null;
    });

    it("the root process owns the tables and has access to them", () => {
      const table = createNamed({protection: "private"});

      assert.strictEqual(table.owner, ERTS.INIT_PID);
      assert.isTrue(EtsTables.isOwned(table));
      assert.strictEqual(EtsTables.find(myTable, "write"), table);

      EtsTables.delete(table);

      assert.strictEqual(EtsTables.find(myTable, "write"), "id");
    });

    it("the root process fixes the tables", () => {
      const table = create();

      EtsTables.fix(table, time);
      assert.deepStrictEqual([...table.fixations], [[ERTS.INIT_PID, 1]]);

      EtsTables.unfix(table);
      assert.strictEqual(table.fixations.size, 0);
      assert.strictEqual(EtsTables.fixed.size, 0);
    });

    it("only the root process is alive", () => {
      const {node, segments} = ERTS.INIT_PID;
      const copy = Type.pid(node, segments.slice());

      assert.strictEqual(EtsTables.livePid(copy), ERTS.INIT_PID);
      assert.isNull(EtsTables.livePid(Scheduler.pidFor(1)));
      assert.isNull(EtsTables.livePid(myTable));
    });

    it("only the root process can be an heir", () => {
      const rootPidCopy = Type.pid(NodeTable.CLIENT_NODE, [
        0,
        0,
        NodeTable.clientCreation,
      ]);
      const rootHeir = {pid: rootPidCopy, data: null};
      const otherHeir = {pid: Scheduler.pidFor(3), data: null};

      assert.deepStrictEqual(create({heir: rootHeir}).heir, rootHeir);
      assert.isNull(create({heir: otherHeir}).heir);
    });
  });
});
