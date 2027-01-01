/* eslint-disable hologram/no-term-field-access -- the entries, not terms */

"use strict";

import {
  assert,
  assertBoxedFalse,
  defineRuntimeGlobals,
  installOpfs,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import ApplicationEnv from "../../../assets/js/erts/application_env.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Erlang_Persistent_Term from "../../../assets/js/erlang/persistent_term.mjs";
import FileSystem from "../../../assets/js/file_system.mjs";
import HologramRuntimeError from "../../../assets/js/errors/runtime_error.mjs";
import MemoryStorage from "../../../assets/js/memory_storage.mjs";
import OsEnv from "../../../assets/js/erts/os_env.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import SharedState from "../../../assets/js/erts/shared_state.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("SharedState", () => {
  const originalHandlers = Threads.handlers;
  const originalScheduler = ERTS.scheduler;

  const app = Type.atom("my_app");
  const key = Type.atom("my_key");

  // The test's ends of the channels.
  let peerPorts;

  // Makes the names of atoms that aren't in the table yet.
  let atomCount = 0;
  const newName = () => `shared_state_test_${++atomCount}`;

  const serialize = (term) => Serializer.serialize(term, "client");

  const waitUntil = async (condition) => {
    while (!condition()) {
      await waitForEventLoop();
    }
  };

  // Connects this thread with the peer slot, and returns a function that resolves with the bodies that
  // the peer got, once there are that many.
  const connectPeer = (peerSlot) => {
    const {port1, port2} = new MessageChannel();
    const received = [];

    peerPorts.push(port2);
    port2.onmessage = ({data}) => received.push(data.body);
    Threads.connect(Threads.ownSlot, peerSlot, port1);

    return async (count) => {
      await waitUntil(() => received.length >= count);
      // Anything sent too much would arrive by then.
      await waitForEventLoop();

      return received;
    };
  };

  // Makes this thread the given slot, and connects it with one peer: a worker for the page, and the page
  // for a worker.
  const becomeSlot = (slot) => {
    Threads.ownSlot = slot;

    if (slot === 0) {
      Threads.slotStates.set(1, "ready");
    }

    return connectPeer(slot === 0 ? 1 : 0);
  };

  const erase = Erlang_Persistent_Term["erase/1"];
  const get = Erlang_Persistent_Term["get/2"];
  const put = Erlang_Persistent_Term["put/2"];

  // Can't be read back, as the serializer separates the parts of a PID with this character.
  const unreadablePid = Type.pid("a\x7Fb@host", [1, 2, 3]);

  // The stores, each with one key.
  const stores = {
    appEnv: {
      key: serialize(Type.tuple([app, key])),
      delete: () => ApplicationEnv.delete(app, key),
      get: () => ApplicationEnv.get(app, key, null)?.value ?? null,
      put: (text) => ApplicationEnv.put(app, key, Type.atom(text)),
      serialized: (text) => serialize(Type.atom(text)),
    },
    env: {
      key: "NAME",
      delete: () => OsEnv.delete("NAME"),
      get: () => OsEnv.get("NAME") ?? null,
      put: (text) => OsEnv.put("NAME", text),
      serialized: (text) => text,
    },
    persistentTerm: {
      key: serialize(key),
      delete: () => erase(key),
      get: () => get(key, null)?.value ?? null,
      put: (text) => put(key, Type.atom(text)),
      serialized: (text) => serialize(Type.atom(text)),
    },
  };

  // Applies a change that the slot made to the store's key. Text null deletes it.
  const applyChange = (kind, slot, clock, text) =>
    SharedState.applyEntry({
      type: "entry",
      kind: kind,
      key: stores[kind].key,
      value: text === null ? null : stores[kind].serialized(text),
      clock: clock,
      origin: slot,
      number: 1,
    });

  beforeEach(() => {
    peerPorts = [];

    // The values of the tests, and what the functions they call return, so that they add nothing to what a
    // test counts.
    ["false", "mine", "ok", "other", "other_1", "other_2", "true"].forEach(
      (name) => Type.atom(name),
    );

    Scheduler.reset();
    Threads.reset();
    Threads.handlers = {};
    ERTS.scheduler = Scheduler;
    ERTS.threads = Threads;

    ApplicationEnv.clear();
    MemoryStorage.data = {};
    OsEnv.clear();
    SharedState.install();
  });

  afterEach(() => {
    sinon.restore();
    SharedState.reset();
    peerPorts.forEach((port) => port.close());

    ApplicationEnv.clear();
    MemoryStorage.data = {};
    OsEnv.clear();
    Scheduler.reset();
    Threads.reset();

    Threads.handlers = originalHandlers;
    ERTS.clockFloor = 0;
    ERTS.clockOffset = 0;
    ERTS.scheduler = originalScheduler;
    ERTS.threads = null;
    ERTS.workingDirectory = "/$hologram/files";
  });

  for (const [kind, store] of Object.entries(stores)) {
    describe(`${kind} changes`, () => {
      it("are posted with the clock of the change", async () => {
        const receive = becomeSlot(0);

        store.put("mine");
        const putClock = Threads.clock;
        store.delete();
        const deleteClock = Threads.clock;

        assert.isAbove(putClock, 0);
        assert.isAbove(deleteClock, putClock);
        assert.isNull(store.get());

        const fields = {type: "entry", kind: kind, key: store.key, origin: 0};

        assert.deepStrictEqual(await receive(2), [
          {
            ...fields,
            value: store.serialized("mine"),
            clock: putClock,
            number: 1,
          },
          {...fields, value: null, clock: deleteClock, number: 2},
        ]);
      });

      it("of another thread are applied, and not posted again", async () => {
        const receive = becomeSlot(0);

        applyChange(kind, 1, 10, "other");
        assert.equal(store.get(), "other");

        applyChange(kind, 1, 11, null);
        assert.isNull(store.get());

        assert.deepStrictEqual(await receive(0), []);
      });

      for (const ownSlot of [0, 2]) {
        describe(`made at the same time as another thread's, in slot ${ownSlot}`, () => {
          let clock;

          // Slot 1 is above the page's and below the other one.
          beforeEach(() => {
            becomeSlot(ownSlot);
          });

          const change = (text) => {
            if (text === null) {
              store.delete();
            } else {
              store.put(text);
            }

            clock = Threads.clock;
          };

          it("win over an older write", () => {
            change("mine");
            applyChange(kind, 1, clock - 1, "other");

            assert.equal(store.get(), "mine");
          });

          it("lose to a newer write", () => {
            change("mine");
            applyChange(kind, 1, clock + 1, "other");

            assert.equal(store.get(), "other");
          });

          it("are settled by the slots when the clocks are equal", () => {
            change("mine");
            applyChange(kind, 1, clock, "other");

            assert.equal(store.get(), ownSlot === 0 ? "other" : "mine");
          });

          it("win over an older delete", () => {
            change("mine");
            applyChange(kind, 1, clock - 1, null);

            assert.equal(store.get(), "mine");
          });

          it("lose to a newer delete", () => {
            change("mine");
            applyChange(kind, 1, clock + 1, null);

            assert.isNull(store.get());
          });

          it("keep a key deleted against an older write", () => {
            change("mine");
            change(null);
            applyChange(kind, 1, clock - 1, "other");

            assert.isNull(store.get());
          });

          it("give a deleted key a newer write", () => {
            change(null);
            applyChange(kind, 1, clock + 1, "other");

            assert.equal(store.get(), "other");
          });
        });
      }

      it("of two other threads end the same in both orders", () => {
        applyChange(kind, 1, 10, "other_1");
        applyChange(kind, 2, 11, "other_2");
        assert.equal(store.get(), "other_2");

        SharedState.reset();

        applyChange(kind, 2, 11, "other_2");
        applyChange(kind, 1, 10, "other_1");
        assert.equal(store.get(), "other_2");
      });
    });
  }

  it("an application env value that can't be written or read back raises, and changes nothing", async () => {
    const receive = becomeSlot(0);
    ApplicationEnv.put(app, key, Type.atom("mine"));

    assert.throws(
      () => ApplicationEnv.put(app, key, () => null),
      HologramRuntimeError,
    );

    // The entry before it isn't put either.
    assert.throws(
      () =>
        ApplicationEnv.putAll([
          [app, key, Type.atom("other")],
          [app, Type.atom("my_other_key"), () => null],
        ]),
      HologramRuntimeError,
    );

    // It can be written, but not read back.
    assert.throws(
      () => ApplicationEnv.put(app, key, unreadablePid),
      HologramRuntimeError,
    );

    assert.equal(stores.appEnv.get(), "mine");

    const kinds = (await receive(1)).map(({kind}) => kind);
    assert.lengthOf(
      kinds.filter((kind) => kind === "appEnv"),
      1,
    );
  });

  describe("persistent terms", () => {
    const persistentTermEntries = async (receive, count) =>
      (await receive(count)).filter(({kind}) => kind === "persistentTerm");

    it("raise for a key or a value that can't be written, and don't change", async () => {
      const receive = becomeSlot(0);
      put(key, Type.atom("mine"));

      assert.throws(() => put(key, () => null), HologramRuntimeError);
      assert.throws(() => put(() => null, key), HologramRuntimeError);

      assert.equal(stores.persistentTerm.get(), "mine");
      assert.lengthOf(Object.keys(MemoryStorage.data), 1);
      assert.lengthOf(await persistentTermEntries(receive, 1), 1);
    });

    it("raise for a value that can't be read back or a key that changes when it is, and don't change", async () => {
      const receive = becomeSlot(0);

      // The serializer separates the parts of a capture with this character too.
      const capture = Type.functionCapture("MyModule", "my\x7Ffun", 1, []);

      put(key, Type.atom("mine"));

      assert.throws(() => put(key, unreadablePid), HologramRuntimeError);
      assert.throws(() => put(unreadablePid, key), HologramRuntimeError);
      assert.throws(() => put(capture, key), HologramRuntimeError);

      assert.equal(stores.persistentTerm.get(), "mine");
      assert.lengthOf(Object.keys(MemoryStorage.data), 1);
      assert.lengthOf(await persistentTermEntries(receive, 1), 1);
    });

    // Otherwise a term that another thread put at the same time would be gone, though erase/1 said that
    // there was none.
    it("post nothing when there is no term to erase", async () => {
      const receive = becomeSlot(0);

      assertBoxedFalse(erase(key));
      applyChange("persistentTerm", 1, 1, "other");

      assert.equal(stores.persistentTerm.get(), "other");
      assert.deepStrictEqual(await persistentTermEntries(receive, 0), []);
    });

    it("of another thread are in get/0 and info/0, with their keys", () => {
      put(key, Type.atom("mine"));

      const otherKey = Type.tuple([app, Type.bitstring("other")]);

      SharedState.applyEntry({
        kind: "persistentTerm",
        key: serialize(otherKey),
        value: serialize(Type.integer(123)),
        clock: 1,
        origin: 1,
      });

      assert.sameDeepMembers(
        Type.listToArray(Erlang_Persistent_Term["get/0"]()),
        [
          Type.tuple([key, Type.atom("mine")]),
          Type.tuple([otherKey, Type.integer(123)]),
        ],
      );

      assert.deepStrictEqual(
        Type.mapGet(Erlang_Persistent_Term["info/0"](), Type.atom("count")),
        Type.integer(2),
      );
    });

    it("keep keys apart that only their hashes tell apart", () => {
      const key1 = Type.reference("a@host", 1, [5]);
      const key2 = Type.reference("a@host", 1, [5, 0]);

      put(key1, Type.integer(1));
      put(key2, Type.integer(2));

      SharedState.applyEntry({
        kind: "persistentTerm",
        key: serialize(key1),
        value: null,
        clock: Threads.clock + 1,
        origin: 1,
      });

      assert.isNull(get(key1, null));
      assert.deepStrictEqual(get(key2, null), Type.integer(2));
    });

    it("put by put_new/2 are posted, but not when the key is there", async () => {
      const receive = becomeSlot(0);
      const putNew = Erlang_Persistent_Term["put_new/2"];

      putNew(key, Type.atom("mine"));
      putNew(key, Type.atom("mine"));

      const entries = await persistentTermEntries(receive, 1);

      assert.deepStrictEqual(
        entries.map(({key, value}) => [key, value]),
        [[stores.persistentTerm.key, serialize(Type.atom("mine"))]],
      );
    });
  });

  it("a change that can't be posted raises, and leaves nothing for the snapshot", () => {
    sinon.stub(Threads, "postEntry").throws(new Error("my_error"));

    assert.throws(() => OsEnv.put("NAME", "mine"), "my_error");

    assert.isNull(stores.env.get());
    assert.deepStrictEqual(SharedState.snapshot().changes, []);
  });

  describe("the working directory", () => {
    const FILES = "/$hologram/files";

    let originalStorage;

    const applyPath = (slot, clock, path) =>
      SharedState.applyEntry({
        type: "entry",
        kind: "workingDirectory",
        key: null,
        value: path,
        clock: clock,
        origin: slot,
        number: 1,
      });

    const workingDirectoryEntries = async (receive, count) =>
      (await receive(count)).filter(({kind}) => kind === "workingDirectory");

    beforeEach(() => {
      originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");

      installOpfs().files.set(
        "hologram_files",
        new Map([
          ["a.txt", "a"],
          ["dir", new Map()],
        ]),
      );
    });

    afterEach(() => {
      if (originalStorage) {
        Object.defineProperty(navigator, "storage", originalStorage);
      } else {
        delete navigator.storage;
      }
    });

    it("is posted when it changes, but not when the change fails", async () => {
      const receive = becomeSlot(0);

      await FileSystem.setWorkingDirectory("a.txt");
      await FileSystem.setWorkingDirectory("missing");
      await FileSystem.setWorkingDirectory("dir");
      const {clock} = Threads;

      const entries = await workingDirectoryEntries(receive, 1);

      assert.deepStrictEqual(
        entries.map(({key, value, clock, origin}) => [
          key,
          value,
          clock,
          origin,
        ]),
        [[null, `${FILES}/dir`, clock, 0]],
      );
    });

    it("of another thread is taken over, and not posted again", async () => {
      const receive = becomeSlot(0);

      applyPath(1, 1, `${FILES}/other`);

      assert.equal(ERTS.workingDirectory, `${FILES}/other`);
      assert.deepStrictEqual(await workingDirectoryEntries(receive, 0), []);
    });

    it("is the one of the newer change", async () => {
      becomeSlot(0);
      await FileSystem.setWorkingDirectory("dir");
      const {clock} = Threads;

      applyPath(1, clock - 1, `${FILES}/older`);
      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);

      applyPath(1, clock + 1, `${FILES}/newer`);
      assert.equal(ERTS.workingDirectory, `${FILES}/newer`);
    });

    it("is in the snapshot with its stamp once it was changed", async () => {
      assert.deepStrictEqual(SharedState.snapshot().changes, []);

      await FileSystem.setWorkingDirectory("dir");
      const {clock} = Threads;
      const snapshot = structuredClone(SharedState.snapshot());

      SharedState.reset();
      ERTS.workingDirectory = FILES;
      SharedState.restore(snapshot);
      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);

      applyPath(1, clock - 1, `${FILES}/older`);
      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);
    });

    it("isn't posted once reset() was called", async () => {
      const receive = becomeSlot(0);
      SharedState.reset();

      await FileSystem.setWorkingDirectory("dir");

      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);
      assert.deepStrictEqual(await workingDirectoryEntries(receive, 0), []);
    });
  });

  describe("atoms", () => {
    const names = (bodies) => bodies.map((body) => body.names ?? body.name);

    it("arrive before the message that needs them", async () => {
      const receive = becomeSlot(0);
      const [name1, name2] = [newName(), newName()];

      Type.atom(name1);
      Type.atom(name2);
      Type.atom(name1);
      Threads.post(1, {type: "message", name: "a"});

      const bodies = await receive(2);

      assert.deepStrictEqual(bodies[0], {
        type: "entry",
        kind: "atoms",
        names: [name1, name2],
        origin: 0,
        number: 1,
      });

      assert.deepStrictEqual(names(bodies), [[name1, name2], "a"]);
    });

    it("arrive before the entry that needs them", async () => {
      const receive = becomeSlot(0);
      const name = newName();

      ApplicationEnv.put(app, key, Type.atom(name));
      const bodies = await receive(2);

      assert.deepStrictEqual(
        bodies.map(({kind, number}) => [kind, number]),
        [
          ["atoms", 1],
          ["appEnv", 2],
        ],
      );
    });

    it("are posted together once the running code is done, when nothing else is", async () => {
      const receive = becomeSlot(0);
      const [name1, name2] = [newName(), newName()];

      Type.atom(name1);
      Type.atom(name2);

      assert.deepStrictEqual(names(await receive(1)), [[name1, name2]]);
    });

    it("of another thread are added, and not posted again", async () => {
      const receive = becomeSlot(0);
      const [name1, name2] = [newName(), newName()];

      SharedState.applyEntry({kind: "atoms", names: [name1], origin: 1});
      assert.isNotNull(Type.existingAtom(name1));

      SharedState.applyEntry({
        kind: "appEnv",
        key: stores.appEnv.key,
        value: serialize(Type.atom("other")).replace("other", name2),
        clock: 1,
        origin: 1,
      });
      assert.equal(stores.appEnv.get(), name2);

      assert.deepStrictEqual(await receive(0), []);
    });
  });

  describe("rules", () => {
    const frame1 = {policy_digest: "1", rules: {"MyApp.Doc": {policy: {}}}};
    const frame2 = {policy_digest: "2", rules: {}};

    it("arrive before the message sent after them, in order", async () => {
      const receive = becomeSlot(0);

      SharedState.shareRules(frame1);
      SharedState.shareRules(frame2);
      Threads.post(1, {type: "my_message"});

      assert.deepStrictEqual(await receive(3), [
        {type: "entry", kind: "rules", frame: frame1, origin: 0, number: 1},
        {type: "entry", kind: "rules", frame: frame2, origin: 0, number: 2},
        {type: "my_message"},
      ]);
    });

    it("are all in the snapshot, in order", () => {
      SharedState.shareRules(frame1);
      SharedState.shareRules(frame2);

      assert.deepStrictEqual(SharedState.snapshot().rules, [frame1, frame2]);
    });

    it("are forgotten by reset()", () => {
      SharedState.shareRules(frame1);
      SharedState.reset();

      assert.deepStrictEqual(SharedState.snapshot().rules, []);
    });
  });

  describe("snapshot() and restore()", () => {
    const restoreInWorker = (snapshot) => {
      const copy = structuredClone(snapshot);

      SharedState.reset();
      ApplicationEnv.clear();
      MemoryStorage.data = {};
      OsEnv.clear();
      Threads.reset();
      Threads.ownSlot = 2;

      SharedState.restore(copy);
    };

    it("have the changes of every thread, with their stamps", () => {
      OsEnv.put("PUT", "a");
      OsEnv.put("DELETED", "b");
      OsEnv.delete("DELETED");
      ApplicationEnv.put(app, key, Type.atom("mine"));
      put(key, Type.atom("mine"));
      put(app, Type.atom("mine"));
      erase(app);
      applyChange("env", 1, 1e15, "other");

      const {clock} = Threads;

      restoreInWorker(SharedState.snapshot());

      assert.deepStrictEqual(OsEnv.entries(), [
        ["NAME", "other"],
        ["PUT", "a"],
      ]);
      assert.equal(stores.appEnv.get(), "mine");
      assert.equal(stores.persistentTerm.get(), "mine");
      assert.lengthOf(Object.keys(MemoryStorage.data), 1);

      const change = {kind: "env", value: "late", clock: 1, origin: 1};
      ["DELETED", "NAME", "PUT"].forEach((name) =>
        SharedState.applyEntry({...change, key: name}),
      );
      applyChange("appEnv", 1, 1, "other");
      applyChange("persistentTerm", 1, 1, "other");
      SharedState.applyEntry({
        ...change,
        kind: "persistentTerm",
        key: serialize(app),
        value: serialize(Type.atom("other")),
      });

      assert.deepStrictEqual(OsEnv.entries(), [
        ["NAME", "other"],
        ["PUT", "a"],
      ]);
      assert.equal(stores.appEnv.get(), "mine");
      assert.equal(stores.persistentTerm.get(), "mine");
      assert.lengthOf(Object.keys(MemoryStorage.data), 1);

      SharedState.applyEntry({...change, key: "PUT", clock: clock + 1});
      assert.equal(OsEnv.get("PUT"), "late");
    });

    it("have persistent terms with keys of many types", () => {
      const keys = [
        Type.bitstring("my_key"),
        Type.float(-0.0),
        Type.map([[app, Type.list([key])]]),
        Type.pid("a@host", [1, 2, 3]),
        Type.reference("a@host", 1, [5, 0]),
        Type.tuple([app, Type.integer(1)]),
      ];

      keys.forEach((term, index) => put(term, Type.integer(index)));
      restoreInWorker(SharedState.snapshot());

      assert.deepStrictEqual(
        keys.map((term) => get(term, null)),
        keys.map((_term, index) => Type.integer(index)),
      );
    });

    it("leave out the env that each thread starts with, unless it was changed", () => {
      const elixir = Type.atom("elixir");
      const dbgCallback = Type.atom("dbg_callback");

      assert.deepStrictEqual(SharedState.snapshot().changes, []);

      ApplicationEnv.delete(elixir, dbgCallback);
      restoreInWorker(SharedState.snapshot());

      assert.isNull(ApplicationEnv.get(elixir, dbgCallback, null));
      assert.lengthOf(Type.listToArray(ApplicationEnv.getAll(elixir)), 3);
    });

    it("have the new atoms of every thread, also the ones not posted yet, but not the whole table", async () => {
      const [name1, name2, name3] = [newName(), newName(), newName()];

      Type.atom(name1);
      await waitForEventLoop();
      SharedState.applyEntry({kind: "atoms", names: [name2], origin: 1});
      Type.atom(name3);

      assert.deepStrictEqual(SharedState.snapshot().atoms, [
        name1,
        name2,
        name3,
      ]);
    });

    it("add the atoms to the table", () => {
      const name = newName();
      restoreInWorker({atoms: [name], changes: []});

      assert.isNotNull(Type.existingAtom(name));
    });
  });
});
