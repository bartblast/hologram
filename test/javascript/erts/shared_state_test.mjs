/* eslint-disable hologram/no-term-field-access -- the entries, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import ApplicationEnv from "../../../assets/js/erts/application_env.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramRuntimeError from "../../../assets/js/errors/runtime_error.mjs";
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

  // The two stores, each with one key.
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

    // The values of the tests, so that they add nothing to what a test counts.
    ["mine", "other", "other_1", "other_2"].forEach((name) => Type.atom(name));

    Scheduler.reset();
    Threads.reset();
    Threads.handlers = {};
    ERTS.scheduler = Scheduler;
    ERTS.threads = Threads;

    ApplicationEnv.clear();
    OsEnv.clear();
    SharedState.install();
  });

  afterEach(() => {
    sinon.restore();
    SharedState.reset();
    peerPorts.forEach((port) => port.close());

    ApplicationEnv.clear();
    OsEnv.clear();
    Scheduler.reset();
    Threads.reset();

    Threads.handlers = originalHandlers;
    ERTS.clockOffset = 0;
    ERTS.scheduler = originalScheduler;
    ERTS.threads = null;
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

  it("a value that can't be written raises, and changes nothing", async () => {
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

    assert.equal(stores.appEnv.get(), "mine");

    const kinds = (await receive(1)).map(({kind}) => kind);
    assert.lengthOf(
      kinds.filter((kind) => kind === "appEnv"),
      1,
    );
  });

  it("a change that can't be posted raises, and leaves nothing for the snapshot", () => {
    sinon.stub(Threads, "postEntry").throws(new Error("my_error"));

    assert.throws(() => OsEnv.put("NAME", "mine"), "my_error");

    assert.isNull(stores.env.get());
    assert.deepStrictEqual(SharedState.snapshot().changes, []);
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

  describe("snapshot() and restore()", () => {
    const restoreInWorker = (snapshot) => {
      const copy = structuredClone(snapshot);

      SharedState.reset();
      ApplicationEnv.clear();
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
      applyChange("env", 1, 1e15, "other");

      const {clock} = Threads;

      restoreInWorker(SharedState.snapshot());

      assert.deepStrictEqual(OsEnv.entries(), [
        ["NAME", "other"],
        ["PUT", "a"],
      ]);
      assert.equal(stores.appEnv.get(), "mine");

      const change = {kind: "env", value: "late", clock: 1, origin: 1};
      ["DELETED", "NAME", "PUT"].forEach((name) =>
        SharedState.applyEntry({...change, key: name}),
      );
      applyChange("appEnv", 1, 1, "other");

      assert.deepStrictEqual(OsEnv.entries(), [
        ["NAME", "other"],
        ["PUT", "a"],
      ]);
      assert.equal(stores.appEnv.get(), "mine");

      SharedState.applyEntry({...change, key: "PUT", clock: clock + 1});
      assert.equal(OsEnv.get("PUT"), "late");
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
