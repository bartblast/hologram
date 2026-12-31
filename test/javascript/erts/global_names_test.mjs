"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import GlobalNames from "../../../assets/js/erts/global_names.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const name1 = Type.atom("my_name_1");
const name2 = Type.atom("my_name_2");
const name3 = Type.atom("my_name_3");

// An equal PID that is another object, as a decoder builds it.
function copyPid(pid) {
  return Type.pid(pid.node, pid.segments.slice());
}

// PIDs that no live process of this client has.
function deadAndForeignPids() {
  const {node, segments} = ERTS.INIT_PID;
  const [id, serial, creation] = segments;

  return [
    Scheduler.pidFor(123),
    Type.pid("my_node@my_host", segments),
    Type.pid(node, [id, serial, creation + 1]),
  ];
}

// Returns the PID of a new process, which stays alive.
function spawnWaiting() {
  const process = Scheduler.spawn(() => Scheduler.pause(null), []);

  Scheduler.run();
  assert.strictEqual(process.status, "waiting");

  return process.pid;
}

describe("GlobalNames", () => {
  let pid1, pid2;

  beforeEach(() => {
    Scheduler.reset();
    ERTS.scheduler = Scheduler;

    pid1 = spawnWaiting();
    pid2 = spawnWaiting();
  });

  afterEach(() => {
    Scheduler.reset();
    ERTS.scheduler = null;
  });

  it("is available as ERTS.globalNames", () => {
    assert.strictEqual(ERTS.globalNames, GlobalNames);
  });

  describe("lookup()", () => {
    it("the PID of the process with the name", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid2);

      assert.strictEqual(GlobalNames.lookup(name1), pid1);
      assert.strictEqual(GlobalNames.lookup(name2), pid2);
    });

    it("null when nobody has the name", () => {
      GlobalNames.register(name1, pid1);

      assert.isNull(GlobalNames.lookup(name2));
    });

    it("finds a name that is a compound term by an equal one", () => {
      const buildName = () =>
        Type.tuple([Type.atom("my_key"), Type.bitstring("abc")]);

      GlobalNames.register(buildName(), pid1);

      assert.strictEqual(GlobalNames.lookup(buildName()), pid1);
    });

    it("tells 1 from 1.0", () => {
      GlobalNames.register(Type.integer(1), pid1);

      assert.isNull(GlobalNames.lookup(Type.float(1.0)));

      GlobalNames.register(Type.float(1.0), pid2);

      assert.strictEqual(GlobalNames.lookup(Type.integer(1)), pid1);
      assert.strictEqual(GlobalNames.lookup(Type.float(1.0)), pid2);
    });

    it("tells apart equal references with different numbers of ID words", () => {
      const {node, creation} = ERTS.uniqueReference();
      const ref1 = Type.reference(node, creation, [5]);
      const ref2 = Type.reference(node, creation, [5, 0]);

      GlobalNames.register(ref1, pid1);

      assert.isNull(GlobalNames.lookup(ref2));

      GlobalNames.register(ref2, pid2);

      assert.strictEqual(GlobalNames.lookup(ref1), pid1);
      assert.strictEqual(GlobalNames.lookup(ref2), pid2);
    });
  });

  describe("names()", () => {
    it("no names", () => {
      assert.deepStrictEqual(GlobalNames.names(), []);
    });

    it("the names of all processes", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid2);
      GlobalNames.register(name3, pid1);

      assert.sameMembers(GlobalNames.names(), [name1, name2, name3]);
    });
  });

  describe("namesOf()", () => {
    it("the names of the process, oldest first, also for a copy of its PID", () => {
      GlobalNames.register(name3, pid1);
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid2);

      assert.deepStrictEqual(GlobalNames.namesOf(pid1), [name3, name1]);
      assert.deepStrictEqual(GlobalNames.namesOf(copyPid(pid1)), [
        name3,
        name1,
      ]);
    });

    it("no names", () => {
      GlobalNames.register(name1, pid1);

      assert.deepStrictEqual(GlobalNames.namesOf(pid2), []);
    });

    it("a PID that no live process of this client has", () => {
      GlobalNames.register(name1, ERTS.INIT_PID);

      for (const pid of deadAndForeignPids()) {
        assert.deepStrictEqual(GlobalNames.namesOf(pid), []);
      }
    });
  });

  describe("register()", () => {
    it("keeps the process's own PID object when given a copy", () => {
      GlobalNames.register(name1, copyPid(pid1));

      assert.strictEqual(GlobalNames.lookup(name1), pid1);
    });

    it("takes the name from the process that has it", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid1);
      GlobalNames.register(name1, pid2);

      assert.strictEqual(GlobalNames.lookup(name1), pid2);
      assert.deepStrictEqual(GlobalNames.namesOf(pid1), [name2]);
      assert.deepStrictEqual(GlobalNames.namesOf(pid2), [name1]);
    });

    it("makes a name the process has already its newest one", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid1);
      GlobalNames.register(name1, pid1);

      assert.deepStrictEqual(GlobalNames.namesOf(pid1), [name2, name1]);
    });

    it("keeps nothing for a PID that no live process of this client has", () => {
      for (const pid of deadAndForeignPids()) {
        GlobalNames.register(name1, pid);

        assert.isNull(GlobalNames.lookup(name1));
        assert.strictEqual(GlobalNames.byPid.size, 0);
      }
    });

    it("frees a taken name for a PID that no live process of this client has", () => {
      for (const pid of deadAndForeignPids()) {
        GlobalNames.register(name1, pid1);
        GlobalNames.register(name1, pid);

        assert.isNull(GlobalNames.lookup(name1));
        assert.strictEqual(GlobalNames.byPid.size, 0);
      }
    });
  });

  describe("releaseOwnedBy()", () => {
    it("frees all names of the process and keeps the others", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid2);
      GlobalNames.register(name3, pid1);

      GlobalNames.releaseOwnedBy(pid1);

      assert.deepStrictEqual(GlobalNames.names(), [name2]);
      assert.deepStrictEqual(GlobalNames.namesOf(pid1), []);
      assert.deepStrictEqual(GlobalNames.namesOf(pid2), [name2]);
      assert.strictEqual(GlobalNames.byPid.size, 1);
    });

    it("does nothing for a process with no names", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.releaseOwnedBy(pid2);

      assert.strictEqual(GlobalNames.lookup(name1), pid1);
    });
  });

  it("reset()", () => {
    GlobalNames.register(name1, pid1);
    GlobalNames.register(name2, pid2);

    GlobalNames.reset();

    assert.deepStrictEqual(GlobalNames.names(), []);
    assert.strictEqual(GlobalNames.byPid.size, 0);
  });

  describe("unregister()", () => {
    it("frees the name and keeps the process's other names", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.register(name2, pid1);

      GlobalNames.unregister(name1);

      assert.isNull(GlobalNames.lookup(name1));
      assert.deepStrictEqual(GlobalNames.namesOf(pid1), [name2]);
    });

    it("keeps nothing for a process whose last name it frees", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.unregister(name1);

      assert.strictEqual(GlobalNames.byPid.size, 0);
    });

    it("does nothing when nobody has the name", () => {
      GlobalNames.register(name1, pid1);
      GlobalNames.unregister(name2);

      assert.deepStrictEqual(GlobalNames.names(), [name1]);
    });
  });

  describe("without a scheduler", () => {
    beforeEach(() => {
      ERTS.scheduler = null;
    });

    it("the root process can have names", () => {
      GlobalNames.register(name1, copyPid(ERTS.INIT_PID));

      assert.strictEqual(GlobalNames.lookup(name1), ERTS.INIT_PID);
      assert.deepStrictEqual(GlobalNames.namesOf(ERTS.INIT_PID), [name1]);
    });

    it("no other process can", () => {
      GlobalNames.register(name1, pid1);

      assert.isNull(GlobalNames.lookup(name1));
      assert.strictEqual(GlobalNames.byPid.size, 0);
    });
  });
});
