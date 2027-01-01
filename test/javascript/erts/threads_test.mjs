/* eslint-disable hologram/no-term-field-access -- the envelopes, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  sinon,
  waitForEventLoop,
} from "../support/helpers.mjs";

import Erlang from "../../../assets/js/erlang/erlang.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import ProcessNumber from "../../../assets/js/erts/process_number.mjs";
import ProcessStatus from "../../../assets/js/erts/process_status.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Serializer from "../../../assets/js/serializer.mjs";
import Threads from "../../../assets/js/erts/threads.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Threads", () => {
  const originalHandlers = Threads.handlers;
  const originalLastNowMicroseconds = ERTS.lastNowMicroseconds;
  const originalScheduler = ERTS.scheduler;

  // What the handlers were given, oldest first, each as [slot, peerSlot, name of the body].
  let handled;

  // The test's ends of the channels.
  let peerPorts;

  const pair = ProcessNumber.slotPair;

  const waitUntil = async (condition) => {
    while (!condition()) {
      await waitForEventLoop();
    }
  };

  // Connects a slot with a peer whose end the test holds, and returns the peer.
  const connectPeer = (peerSlot, slot = 0) => {
    const {port1, port2} = new MessageChannel();
    const received = [];
    let handledCount = 0;
    let sentCount = 0;

    peerPorts.push(port2);
    port2.onmessage = (event) => received.push(event.data);

    Threads.connect(slot, peerSlot, port1);

    const listener = port1.onmessage;

    port1.onmessage = (event) => {
      listener(event);
      ++handledCount;
    };

    return {
      received: received,

      // Returns the envelopes that the peer got, once there are that many.
      receive: async (count) => {
        await waitUntil(() => received.length >= count);
        return received;
      },

      // Returns once the envelope has arrived, and was handled if it doesn't have to wait.
      send: async (
        body,
        {clock = 0, entries = [], lastNow, now = 0, pageNow, spawns = []} = {},
      ) => {
        port2.postMessage({
          body: body,
          clock: clock,
          knows: {entries: entries, spawns: spawns},
          lastNow: lastNow,
          now: now,
          pageNow: pageNow,
        });

        const number = ++sentCount;
        await waitUntil(() => handledCount >= number);
      },
    };
  };

  const entry = (origin, number, name = `entry_${origin}_${number}`) => ({
    type: "entry",
    name: name,
    origin: origin,
    number: number,
  });

  const message = (name) => ({type: "message", name: name});
  const spawn = (name) => ({type: "spawn", name: name});

  const handledNames = () => handled.map(([_slot, _peerSlot, name]) => name);

  // Makes this thread a new one with the slot, whose root process lives on that slot.
  const becomeThread = (slot) => {
    Scheduler.reset();
    Threads.reset();
    Threads.ownSlot = slot;
  };

  // Calls the function in a process whose home is the given slot.
  const runOnSlot = (slot, fun) => {
    const stub = sinon.stub(Threads, "actingSlot").get(() => slot);

    Scheduler.spawn((stack) => {
      fun();
      return stack.pop();
    }, []);

    stub.restore();
    Scheduler.run();
  };

  beforeEach(() => {
    handled = [];
    peerPorts = [];

    Scheduler.reset();
    Threads.reset();

    const handler = ({name}, peerSlot, slot) =>
      handled.push([slot, peerSlot, name]);

    Threads.handlers = {entry: handler, message: handler, spawn: handler};

    ERTS.lastNowMicroseconds = 0n;
    ERTS.scheduler = Scheduler;
    ERTS.threads = Threads;

    // The reports of processes would be entries between the ones that the tests make.
    sinon.stub(ProcessStatus, "noteArrival");
    sinon.stub(ProcessStatus, "noteEnd");
    sinon.stub(ProcessStatus, "noteStart");
  });

  afterEach(() => {
    sinon.restore();

    peerPorts.forEach((port) => port.close());

    Scheduler.reset();
    Threads.reset();

    Threads.beforePost = null;
    Threads.handlers = originalHandlers;
    ERTS.clockFloor = 0;
    ERTS.clockOffset = 0;
    ERTS.lastNowMicroseconds = originalLastNowMicroseconds;
    ERTS.scheduler = originalScheduler;
    ERTS.threads = null;
  });

  describe("actingSlot", () => {
    it("is the thread's own slot outside a spawned process", () => {
      assert.strictEqual(Threads.actingSlot, 0);

      becomeThread(3);

      assert.strictEqual(Threads.actingSlot, 3);
    });

    it("is the home of the current process, also when the thread's own slot is another one", () => {
      let actingSlot;

      runOnSlot(3, () => {
        actingSlot = Threads.actingSlot;
      });

      assert.strictEqual(actingSlot, 3);
      assert.strictEqual(Threads.actingSlot, 0);
    });

    it("is in the PIDs and references that a process makes", () => {
      let process, ref;

      runOnSlot(3, () => {
        process = Scheduler.spawn((stack) => stack.pop(), []);
        ref = ERTS.uniqueReference();
      });

      assert.strictEqual(ProcessNumber.homeSlot(process.id), 3);
      assert.strictEqual(ProcessNumber.spawnerSlot(process.id), 3);
      assert.strictEqual(ref.idWords[1] & 0x3ffff, 3);
    });

    it("stays the thread's own slot while an envelope for another one is handled", async () => {
      const peer = connectPeer(1, 3);
      let actingSlot, ref;

      Threads.handlers.message = () => {
        actingSlot = Threads.actingSlot;
        ref = ERTS.uniqueReference();
      };

      await peer.send(message("a"));

      assert.strictEqual(actingSlot, 0);
      assert.strictEqual(ERTS.referenceSlot(ref), 0);
    });
  });

  describe("canHaveProcess()", () => {
    it("is true for the page and the started slots", () => {
      Threads.slotStates.set(2, "starting");

      assert.isTrue(Threads.canHaveProcess(0));
      assert.isTrue(Threads.canHaveProcess(2));
      assert.isFalse(Threads.canHaveProcess(3));
    });

    it("is true for an unstarted slot once a spawn to it is known", async () => {
      await connectPeer(1).send(message("m"), {spawns: [[pair(1, 3), 1]]});

      assert.isTrue(Threads.canHaveProcess(3));
      assert.isFalse(Threads.canHaveProcess(2));
    });

    it("is false for a number that is no slot's", () => {
      assert.isFalse(Threads.canHaveProcess(0x3ffff));
    });
  });

  describe("connect()", () => {
    it("handles what was sent to the port before", async () => {
      const {port1, port2} = new MessageChannel();
      peerPorts.push(port2);

      const knows = {entries: [], spawns: []};

      port2.postMessage({body: message("a"), clock: 0, knows: knows, now: 0});
      port2.postMessage({body: message("b"), clock: 0, knows: knows, now: 0});

      Threads.connect(0, 1, port1);
      await waitUntil(() => handled.length === 2);

      assert.deepStrictEqual(handledNames(), ["a", "b"]);
    });

    it("tells the new peer everything the thread has seen with the first envelope", async () => {
      Threads.makeEntry({});

      const peer1 = connectPeer(1);
      await peer1.send(entry(1, 1));
      await peer1.send(message("a"), {spawns: [[pair(1, 2), 4]]});

      const peer2 = connectPeer(2);
      Threads.post(2, message("b"));
      const [envelope] = await peer2.receive(1);

      assert.deepStrictEqual(envelope.knows, {
        entries: [
          [0, 1],
          [1, 1],
        ],
        spawns: [[pair(1, 2), 4]],
      });
    });
  });

  describe("makeEntry()", () => {
    it("numbers the entries from 1 and puts in the thread's own slot, not the acting one", () => {
      Threads.ownSlot = 2;

      assert.deepStrictEqual(Threads.makeEntry({kind: "env"}), {
        kind: "env",
        number: 1,
        origin: 2,
        type: "entry",
      });

      let entry;

      runOnSlot(3, () => {
        entry = Threads.makeEntry({kind: "env"});
      });

      assert.strictEqual(entry.number, 2);
      assert.strictEqual(entry.origin, 2);
    });
  });

  describe("post()", () => {
    it("sends the bodies in order, with the clock, the monotonic time and the page's own time", async () => {
      sinon.stub(performance, "now").returns(200);
      ERTS.clockFloor = 230.5;
      Threads.clock = 7;

      const peer = connectPeer(1);
      Threads.post(1, message("a"));
      Threads.post(1, message("b"));

      const knows = {entries: [], spawns: []};

      assert.deepStrictEqual(await peer.receive(2), [
        {body: message("a"), clock: 7, knows: knows, now: 230.5, pageNow: 200},
        {body: message("b"), clock: 7, knows: knows, now: 230.5, pageNow: 200},
      ]);
    });

    it("leaves out the page's own time in a worker", async () => {
      sinon.stub(performance, "now").returns(200);
      Threads.ownSlot = 2;
      ERTS.clockOffset = 30.5;

      const peer = connectPeer(1, 2);
      Threads.post(1, message("a"));
      const [envelope] = await peer.receive(1);

      assert.strictEqual(envelope.now, 230.5);
      assert.notProperty(envelope, "pageNow");
    });

    it("sends the last value of now/0 once there is one", async () => {
      const peer = connectPeer(1);

      Threads.post(1, message("a"));
      Erlang["now/0"]();
      Threads.post(1, message("b"));

      const [envelope1, envelope2] = await peer.receive(2);

      assert.notProperty(envelope1, "lastNow");
      assert.strictEqual(envelope2.lastNow, ERTS.lastNowMicroseconds);
    });

    it("sends serialized terms that read back the same", async () => {
      const peer = connectPeer(1);
      const term = Type.tuple([Type.atom("a"), ERTS.uniqueReference()]);
      const serialized = Serializer.serialize(term, "client");

      Threads.post(1, {type: "message", term: serialized});
      const [envelope] = await peer.receive(1);

      assert.strictEqual(envelope.body.term, serialized);
    });

    it("sends from the slot of the current process", async () => {
      const pagePeer = connectPeer(1, 0);
      const standInPeer = connectPeer(1, 3);

      runOnSlot(3, () => Threads.post(1, message("a")));
      await standInPeer.receive(1);

      assert.lengthOf(standInPeer.received, 1);
      assert.lengthOf(pagePeer.received, 0);
    });

    it("sends from the given slot", async () => {
      const pagePeer = connectPeer(1, 0);
      const standInPeer = connectPeer(1, 3);

      Threads.post(1, spawn("a"), 3);
      Threads.post(1, message("b"));

      const [envelope1] = await standInPeer.receive(1);
      const [envelope2] = await pagePeer.receive(1);

      assert.strictEqual(envelope1.body.name, "a");

      assert.deepStrictEqual(envelope2.knows, {
        entries: [],
        spawns: [[pair(3, 1), 1]],
      });
    });

    it("sends only the counts that changed since the last envelope to the peer", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);

      await peer1.send(entry(1, 1));
      Threads.post(2, message("a"));
      Threads.post(2, message("b"));
      await peer1.send(entry(1, 2), {spawns: [[pair(1, 3), 5]]});
      Threads.post(2, message("c"));
      Threads.post(1, message("d"));

      const envelopes = await peer2.receive(3);

      assert.deepStrictEqual(
        envelopes.map(({knows}) => knows),
        [
          {entries: [[1, 1]], spawns: []},
          {entries: [], spawns: []},
          {entries: [[1, 2]], spawns: [[pair(1, 3), 5]]},
        ],
      );

      // Tells the thread that made the entries that they have arrived.
      const [envelope] = await peer1.receive(1);

      assert.deepStrictEqual(envelope.knows, {
        entries: [[1, 2]],
        spawns: [[pair(1, 3), 5]],
      });
    });

    it("counts a spawn, and tells every peer but its home about it", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);

      Threads.post(1, spawn("a"));
      Threads.post(1, spawn("b"));
      Threads.post(1, message("c"));
      Threads.post(2, message("d"));

      const envelopes = await peer1.receive(3);
      const knows = {entries: [], spawns: []};

      assert.deepStrictEqual(
        envelopes.map((envelope) => envelope.knows),
        [knows, knows, knows],
      );

      const [envelope] = await peer2.receive(1);

      assert.deepStrictEqual(envelope.knows, {
        entries: [],
        spawns: [[pair(0, 1), 2]],
      });
    });

    it("doesn't tell the count of the own entries with or after them, so the peer handles them at once", async () => {
      const peer = connectPeer(1);
      const entries = ["a", "b"].map((name) => Threads.makeEntry({name: name}));

      entries.forEach((entry) => Threads.post(1, entry));
      Threads.post(1, message("c"));

      const envelopes = await peer.receive(3);

      assert.deepStrictEqual(
        envelopes.map(({knows}) => knows.entries),
        [[], [], []],
      );

      // Plays the peer.
      becomeThread(1);
      const sender = connectPeer(0, 1);

      for (const {body, knows} of envelopes) {
        await sender.send(body, knows);
      }

      assert.deepStrictEqual(handledNames(), ["a", "b", "c"]);
    });

    it("tells a slot the count of the own entries that were sent to another slot of its thread", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);

      Threads.post(1, Threads.makeEntry({name: "a"}));
      Threads.post(2, message("b"));

      const [entryEnvelope] = await peer1.receive(1);
      const [messageEnvelope] = await peer2.receive(1);

      assert.deepStrictEqual(messageEnvelope.knows.entries, [[0, 1]]);

      // Plays the thread that has both slots, and gets the message first.
      becomeThread(1);
      const sender1 = connectPeer(0, 1);
      const sender2 = connectPeer(0, 2);

      await sender2.send(messageEnvelope.body, messageEnvelope.knows);
      assert.deepStrictEqual(handledNames(), []);

      await sender1.send(entryEnvelope.body, entryEnvelope.knows);
      assert.deepStrictEqual(handledNames(), ["a", "b"]);
    });

    it("tells the count of the own entries after an entry when a later one was sent from another slot of the thread", async () => {
      const pagePeer = connectPeer(1, 0);
      const standInPeer = connectPeer(1, 3);
      const entry1 = Threads.makeEntry({name: "a"});
      const entry2 = Threads.makeEntry({name: "b"});

      Threads.post(1, entry1);
      runOnSlot(3, () => Threads.post(1, entry2));
      Threads.post(1, message("c"));

      const pageEnvelopes = await pagePeer.receive(2);
      const [standInEnvelope] = await standInPeer.receive(1);

      assert.deepStrictEqual(
        pageEnvelopes.map(({knows}) => knows.entries),
        [[], [[0, 2]]],
      );

      // Plays the peer, which gets what slot 0 sent first.
      becomeThread(1);
      const pageSender = connectPeer(0, 1);
      const standInSender = connectPeer(3, 1);

      for (const {body, knows} of pageEnvelopes) {
        await pageSender.send(body, knows);
      }

      assert.deepStrictEqual(handledNames(), ["a"]);

      await standInSender.send(standInEnvelope.body, standInEnvelope.knows);
      assert.deepStrictEqual(handledNames(), ["a", "b", "c"]);
    });

    it("counts nothing when the body can't be copied", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);

      await peer2.send(entry(2, 1));

      assert.throws(() =>
        Threads.post(1, {type: "spawn", name: () => "not copyable"}),
      );

      Threads.post(1, message("a"));
      Threads.post(2, message("b"));

      const [envelope1] = await peer1.receive(1);
      const [envelope2] = await peer2.receive(1);

      assert.deepStrictEqual(envelope1.knows, {
        entries: [[2, 1]],
        spawns: [],
      });

      assert.deepStrictEqual(envelope2.knows.spawns, []);
    });
  });

  describe("postEntry()", () => {
    const entryNames = (envelopes) => envelopes.map(({body}) => body.name);

    // Makes this thread the worker in slot 1, and returns the peers in slots 0, 2 and 3.
    const becomeWorker = () => {
      Threads.ownSlot = 1;
      Threads.slotStates.set(1, "ready");

      return [0, 2, 3].map((slot) => connectPeer(slot, 1));
    };

    it("posts the page's entry to every started slot, but not to an adopted one", async () => {
      const peers = [1, 2, 3, 4, 5].map((slot) => connectPeer(slot));

      ["starting", "ready", "retired", "adopted"].forEach((state, index) =>
        Threads.setSlotState(index + 1, state),
      );

      Threads.postEntry({name: "a"});
      Threads.postEntry({name: "b"});
      await peers[2].receive(2);

      assert.deepStrictEqual(
        peers.map(({received}) => entryNames(received)),
        [["a", "b"], ["a", "b"], ["a", "b"], [], []],
      );

      assert.deepStrictEqual(peers[0].received[1].body, entry(0, 2, "b"));
    });

    it("posts the entry of a process on an adopted slot from that slot, numbered with the page's", async () => {
      const [peer0, peer2] = [0, 2].map((slot) => connectPeer(1, slot));
      Threads.setSlotState(1, "ready");
      Threads.setSlotState(2, "adopted");

      Threads.postEntry({name: "a"});
      runOnSlot(2, () => Threads.postEntry({name: "b"}));

      const [first] = await peer0.receive(1);
      const [second] = await peer2.receive(1);

      assert.deepStrictEqual(first.body, entry(0, 1, "a"));
      assert.deepStrictEqual(second.body, entry(0, 2, "b"));
      assert.lengthOf(peer0.received, 1);
    });

    it("posts a worker's entry to the page and to every other started slot", async () => {
      const [peer0, peer2, peer3] = becomeWorker();
      Threads.setSlotState(2, "starting");

      Threads.postEntry({name: "a"});
      await peer2.receive(1);

      assert.deepStrictEqual(entryNames(peer0.received), ["a"]);
      assert.deepStrictEqual(entryNames(peer2.received), ["a"]);
      assert.deepStrictEqual(peer3.received, []);
    });

    it("posts the entries of beforePost first, with a lower number", async () => {
      const peer = connectPeer(1);
      Threads.setSlotState(1, "ready");

      let isPending = true;

      Threads.beforePost = () => {
        if (isPending) {
          isPending = false;
          Threads.postEntry({name: "first"});
        }
      };

      Threads.postEntry({name: "a"});
      isPending = true;
      Threads.post(1, message("b"));

      const envelopes = await peer.receive(4);

      assert.deepStrictEqual(
        envelopes.map(({body}) => [body.name, body.number]),
        [
          ["first", 1],
          ["a", 2],
          ["first", 3],
          ["b", undefined],
        ],
      );
    });

    it("gives a slot that starts the worker's entries that the page hadn't seen", async () => {
      const [peer0, peer2, peer3] = becomeWorker();

      ["a", "b", "c"].forEach((name) => Threads.postEntry({name: name}));

      // The start of slot 2, whose snapshot has the first two entries.
      Threads.handlers.entry = ({slot, state}) =>
        Threads.setSlotState(slot, state);

      await peer0.send(
        {...entry(0, 1), slot: 2, state: "starting"},
        {entries: [[1, 2]]},
      );

      Threads.postEntry({name: "d"});
      assert.deepStrictEqual(entryNames(await peer2.receive(2)), ["c", "d"]);

      // A later state of the slot brings nothing again.
      await peer0.send({...entry(0, 2), slot: 2, state: "ready"});

      // The page has seen everything by the start of slot 3.
      await peer0.send(
        {...entry(0, 3), slot: 3, state: "starting"},
        {entries: [[1, 4]]},
      );

      Threads.postEntry({name: "e"});

      assert.deepStrictEqual(entryNames(await peer3.receive(1)), ["e"]);

      assert.deepStrictEqual(entryNames(await peer2.receive(3)), [
        "c",
        "d",
        "e",
      ]);
    });

    it("puts entries that wait for beforePost after the ones a slot that starts is given", async () => {
      const [, peer2] = becomeWorker();
      Threads.postEntry({name: "a"});

      let isPending = true;

      Threads.beforePost = () => {
        if (isPending) {
          isPending = false;
          Threads.postEntry({name: "b"});
        }
      };

      Threads.setSlotState(2, "starting");
      Threads.postEntry({name: "c"});

      assert.deepStrictEqual(entryNames(await peer2.receive(3)), [
        "a",
        "b",
        "c",
      ]);
    });

    it("takes a confirmation from an adopted slot, but not from another worker", async () => {
      const [peer0, peer2, peer3] = becomeWorker();
      Threads.setSlotState(2, "adopted");

      ["a", "b"].forEach((name) => Threads.postEntry({name: name}));

      await peer2.send(message("x"), {entries: [[1, 1]]});
      await peer3.send(message("y"), {entries: [[1, 2]]});
      Threads.setSlotState(3, "starting");

      assert.deepStrictEqual(entryNames(await peer3.receive(1)), ["b"]);
      assert.deepStrictEqual(entryNames(peer0.received), ["a", "b"]);
      assert.deepStrictEqual(peer2.received, []);
    });

    it("takes a confirmation from an adopted slot only after the start of a slot that it came after", async () => {
      const [peer0, peer2, peer3] = becomeWorker();
      Threads.setSlotState(2, "adopted");

      Threads.handlers.entry = ({slot, state}) =>
        Threads.setSlotState(slot, state);

      ["a", "b"].forEach((name) => Threads.postEntry({name: name}));

      // The page started slot 3 when it had seen only the first entry, and posted this after both. It
      // gets here first, since it comes over another channel.
      await peer2.send(message("x"), {
        entries: [
          [0, 1],
          [1, 2],
        ],
      });

      await peer0.send(
        {...entry(0, 1), slot: 3, state: "starting"},
        {entries: [[1, 1]]},
      );

      assert.deepStrictEqual(entryNames(await peer3.receive(1)), ["b"]);
      assert.deepStrictEqual(handledNames(), ["x"]);
    });

    it("gives a slot the kept entries before anything else that is posted to it, once", async () => {
      const [, peer2] = becomeWorker();
      Threads.postEntry({name: "a"});

      // The worker hasn't heard that the slot was started.
      Threads.post(2, spawn("b"));
      Threads.postEntry({name: "c"});
      Threads.setSlotState(2, "starting");
      Threads.post(2, message("d"));

      const envelopes = await peer2.receive(4);
      assert.deepStrictEqual(entryNames(envelopes), ["a", "b", "c", "d"]);
    });

    it("gives a slot each kept entry with what the worker knew when it made it, and then what it knows now", async () => {
      const [, peer2, peer3] = becomeWorker();
      Threads.setSlotState(2, "ready");

      await peer2.send(entry(2, 1), {spawns: [[pair(2, 0), 1]]});
      Threads.postEntry({name: "a"});
      await peer2.send(entry(2, 2), {spawns: [[pair(2, 0), 2]]});
      Threads.postEntry({name: "b"});
      await peer2.send(entry(2, 3), {spawns: [[pair(2, 0), 3]]});

      Threads.setSlotState(3, "starting");
      Threads.post(3, message("c"));

      const envelopes = await peer3.receive(3);

      assert.deepStrictEqual(
        envelopes.map(({body, knows}) => [body.name, knows]),
        [
          ["a", {entries: [[2, 1]], spawns: [[pair(2, 0), 1]]}],
          ["b", {entries: [[2, 2]], spawns: [[pair(2, 0), 2]]}],
          [
            "c",
            {
              entries: [
                [2, 3],
                [1, 2],
              ],
              spawns: [[pair(2, 0), 3]],
            },
          ],
        ],
      );
    });

    [
      {
        how: "hear of from the page",
        reachSlot3: () => Threads.setSlotState(3, "starting"),
      },
      {how: "post to before they hear of it", reachSlot3: () => {}},
    ].forEach(({how, reachSlot3}) => {
      it(`doesn't block a new slot with the kept entries of two workers that have seen each other's, in a slot they ${how}`, async () => {
        const becomeSlot = (slot, peerSlots) => {
          becomeThread(slot);
          Threads.slotStates = new Map([
            [1, "ready"],
            [2, "ready"],
          ]);

          return peerSlots.map((peerSlot) => connectPeer(peerSlot, slot));
        };

        // Plays worker 1, which makes its entry before it gets the one of worker 2.
        const [, worker2, slot3Of1] = becomeSlot(1, [0, 2, 3]);
        Threads.postEntry({name: "a"});
        await worker2.send(entry(2, 1, "b"), {entries: [[1, 1]]});
        reachSlot3();
        Threads.post(3, message("c"));
        const envelopes1 = await slot3Of1.receive(2);

        // Plays worker 2, which makes its entry after it got the one of worker 1.
        const [, worker1, slot3Of2] = becomeSlot(2, [0, 1, 3]);
        await worker1.send(entry(1, 1, "a"));
        Threads.postEntry({name: "b"});
        reachSlot3();
        Threads.post(3, message("d"));
        const envelopes2 = await slot3Of2.receive(2);

        // Plays the new slot, whose snapshot has neither entry.
        const [sender1, sender2] = becomeSlot(3, [1, 2]);
        handled = [];

        for (const {body, knows} of envelopes1) {
          await sender1.send(body, knows);
        }

        for (const {body, knows} of envelopes2) {
          await sender2.send(body, knows);
        }

        assert.deepStrictEqual(handledNames(), ["a", "b", "c", "d"]);
      });
    });

    it("gives nothing to a slot that the page adopts", async () => {
      const [peer0, peer2] = becomeWorker();
      Threads.postEntry({name: "a"});
      Threads.setSlotState(2, "adopted");
      Threads.postEntry({name: "b"});
      await peer0.receive(2);

      assert.deepStrictEqual(peer2.received, []);
    });

    it("is confirmed by the page after many entries, when it has nothing else to post", async () => {
      const peer = connectPeer(1);
      Threads.setSlotState(1, "ready");

      // Sent together, since waiting for each takes seconds where timers are coarse, like on Windows.
      await Promise.all(
        Array.from({length: 255}, (_item, index) =>
          peer.send(entry(1, index + 1)),
        ),
      );

      await waitForEventLoop();

      assert.deepStrictEqual(peer.received, []);

      await peer.send(entry(1, 256));
      const [envelope] = await peer.receive(1);

      assert.deepStrictEqual(envelope.body, {type: "confirm"});
      assert.deepStrictEqual(envelope.knows.entries, [[1, 256]]);
    });

    it("isn't confirmed by a worker", async () => {
      const [, peer2] = becomeWorker();
      Threads.setSlotState(2, "ready");

      await Promise.all(
        Array.from({length: 256}, (_item, index) =>
          peer2.send(entry(2, index + 1)),
        ),
      );

      await waitForEventLoop();
      assert.deepStrictEqual(peer2.received, []);
    });

    it("needs no handler for a confirmation", async () => {
      const originalReportError = globalThis.reportError;
      globalThis.reportError = sinon.stub();

      try {
        const [peer0] = becomeWorker();
        await peer0.send({type: "confirm"}, {entries: [[1, 0]]});

        sinon.assert.notCalled(globalThis.reportError);
        assert.deepStrictEqual(handled, []);
      } finally {
        globalThis.reportError = originalReportError;
      }
    });
  });

  describe("receiving", () => {
    it("handles the envelopes of a channel in order", async () => {
      const peer = connectPeer(1);

      await peer.send(message("a"));
      await peer.send(spawn("b"));
      await peer.send(entry(1, 1, "c"));
      await peer.send(message("d"));

      assert.deepStrictEqual(handled, [
        [0, 1, "a"],
        [0, 1, "b"],
        [0, 1, "c"],
        [0, 1, "d"],
      ]);
    });

    it("holds a channel until an entry that the sender had seen arrives, while the others go on", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);
      const peer3 = connectPeer(3);

      await peer1.send(message("a"), {entries: [[2, 2]]});
      await peer1.send(message("b"));
      await peer3.send(message("c"));
      await peer2.send(entry(2, 1, "d"));

      assert.deepStrictEqual(handledNames(), ["c", "d"]);

      await peer2.send(entry(2, 2, "e"));

      assert.deepStrictEqual(handledNames(), ["c", "d", "e", "a", "b"]);
    });

    it("holds a channel until a spawn to this slot that the sender knew of arrives, while the others go on", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);
      const peer3 = connectPeer(3);

      await peer1.send(message("a"), {spawns: [[pair(2, 0), 2]]});
      await peer1.send(message("b"));
      await peer3.send(message("c"));
      await peer2.send(spawn("d"));

      assert.deepStrictEqual(handledNames(), ["c", "d"]);

      await peer2.send(spawn("e"));

      assert.deepStrictEqual(handledNames(), ["c", "d", "e", "a", "b"]);
    });

    it("releases a chain of held channels", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);
      const peer3 = connectPeer(3);

      await peer1.send(message("a"), {entries: [[2, 1]]});
      await peer2.send(entry(2, 1, "b"), {spawns: [[pair(3, 0), 1]]});

      assert.deepStrictEqual(handledNames(), []);

      await peer3.send(spawn("c"));

      assert.deepStrictEqual(handledNames(), ["c", "b", "a"]);
    });

    it("waits for a peer that isn't connected yet", async () => {
      const peer1 = connectPeer(1);
      await peer1.send(message("a"), {spawns: [[pair(2, 0), 1]]});

      const peer2 = connectPeer(2);
      await peer2.send(spawn("b"));

      assert.deepStrictEqual(handledNames(), ["b", "a"]);
    });

    it("doesn't wait for a spawn to another slot", async () => {
      const peer = connectPeer(1);

      await peer.send(message("a"), {spawns: [[pair(2, 3), 1]]});

      assert.deepStrictEqual(handledNames(), ["a"]);
    });

    it("doesn't wait for a PID that was never spawned", async () => {
      const peer = connectPeer(1);
      const pid = Erlang["list_to_pid/1"](Type.charlist("<0.77.513>"));

      await peer.send({
        ...message("a"),
        pid: Serializer.serialize(pid, "client"),
      });

      assert.deepStrictEqual(handledNames(), ["a"]);
    });

    it("tells the others nothing of what a held envelope's sender had seen", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);

      await peer1.send(message("a"), {
        clock: 1e15,
        entries: [[3, 1]],
        spawns: [[pair(1, 2), 1]],
      });

      Threads.post(2, message("b"));
      const [envelope] = await peer2.receive(1);

      assert.strictEqual(envelope.clock, 0);
      assert.deepStrictEqual(envelope.knows, {entries: [], spawns: []});
    });

    it("holds an entry until the ones before it have arrived", async () => {
      const peer1 = connectPeer(1);
      const peer2 = connectPeer(2);

      // Thread 4 stands in for two slots here, so its entries come over two channels.
      await peer1.send(entry(4, 2));
      assert.deepStrictEqual(handledNames(), []);

      await peer2.send(entry(4, 1));
      assert.deepStrictEqual(handledNames(), ["entry_4_1", "entry_4_2"]);
    });

    it("handles an entry that comes over two channels once", async () => {
      const pagePeer = connectPeer(1, 0);
      const standInPeer = connectPeer(1, 3);

      await standInPeer.send(entry(1, 1, "a"));
      await pagePeer.send(entry(1, 1, "a"));
      await pagePeer.send(entry(1, 2, "b"));
      await standInPeer.send(entry(1, 2, "b"));
      await standInPeer.send(message("c"));

      assert.deepStrictEqual(handled, [
        [3, 1, "a"],
        [0, 1, "b"],
        [3, 1, "c"],
      ]);
    });

    it("counts the spawns of each slot the thread stands in for on their own", async () => {
      const pagePeer = connectPeer(1, 0);
      const standInPeer = connectPeer(1, 3);
      const peer2 = connectPeer(2, 3);

      await pagePeer.send(message("a"), {spawns: [[pair(1, 3), 1]]});
      await peer2.send(message("b"), {spawns: [[pair(1, 3), 1]]});

      // The spawn is to slot 3, so only what was sent to slot 3 waits for it.
      assert.deepStrictEqual(handledNames(), ["a"]);

      await standInPeer.send(spawn("c"));

      assert.deepStrictEqual(handledNames(), ["a", "c", "b"]);
    });

    it("goes on after a handler raises, and reports the error", async () => {
      const error = new Error("my_message");
      const originalReportError = globalThis.reportError;
      globalThis.reportError = sinon.stub();

      try {
        Threads.handlers.spawn = () => {
          throw error;
        };

        const peer1 = connectPeer(1);
        const peer2 = connectPeer(2);

        await peer1.send(message("a"), {spawns: [[pair(2, 0), 1]]});
        await peer2.send(spawn("b"));

        assert.deepStrictEqual(handledNames(), ["a"]);
        sinon.assert.calledOnceWithExactly(globalThis.reportError, error);
      } finally {
        globalThis.reportError = originalReportError;
      }
    });

    it("moves the clock up to the envelope's, and never down", async () => {
      const peer = connectPeer(1);

      await peer.send(message("a"), {clock: 1e15});
      assert.strictEqual(Threads.clock, 1e15);

      await peer.send(message("b"), {clock: 5});
      assert.strictEqual(Threads.clock, 1e15);
    });

    it("keeps the monotonic time from being below the sender's, without moving the clock", async () => {
      const now = sinon.stub(performance, "now").returns(200);
      const peer = connectPeer(1);

      const assertTime = (expected) => {
        assert.strictEqual(ERTS.clockOffset, 0);

        assert.deepStrictEqual(
          Erlang["monotonic_time/0"](),
          Type.integer(expected),
        );
      };

      await peer.send(message("a"), {now: 230.5});
      assertTime(230_500_000n);

      await peer.send(message("b"), {now: 100});
      assertTime(230_500_000n);

      now.returns(230);
      assertTime(230_500_000n);

      now.returns(231);
      assertTime(231_000_000n);
    });

    it("moves the clock of a worker that's behind up to the page's, and never down", async () => {
      const now = sinon.stub(performance, "now").returns(200);
      Threads.ownSlot = 2;
      ERTS.clockOffset = 25;
      const peer = connectPeer(0, 2);

      // The page's monotonic time is ahead of its clock, by what another worker had sent.
      await peer.send(message("a"), {now: 231, pageNow: 230.5});
      assert.strictEqual(ERTS.clockOffset, 30.5);

      // An envelope that was on its way for a while.
      now.returns(210);
      await peer.send(message("b"), {now: 235, pageNow: 235});
      assert.strictEqual(ERTS.clockOffset, 30.5);
    });

    it("doesn't move the page's clock for what the page sends to itself", async () => {
      const now = sinon.stub(performance, "now").returns(200);
      const {port1, port2} = new MessageChannel();
      Threads.connect(0, 3, port1);
      Threads.connect(3, 0, port2);

      Threads.post(3, message("a"));
      now.returns(210);
      await waitUntil(() => handled.length === 1);

      assert.strictEqual(ERTS.clockOffset, 0);
      assert.strictEqual(ERTS.monotonicTime(), 210);
    });

    it("moves the last value of now/0 up to the sender's, and never down", async () => {
      const peer = connectPeer(1);

      await peer.send(message("a"), {lastNow: 500n});
      assert.strictEqual(ERTS.lastNowMicroseconds, 500n);

      await peer.send(message("b"), {lastNow: 499n});
      await peer.send(message("c"));
      assert.strictEqual(ERTS.lastNowMicroseconds, 500n);
    });
  });

  // The threads of a test share one realm, so the test switches between their times.
  it("threads whose clocks are rounded at different moments don't drive each other ahead", () => {
    const GRID = 1;
    const TRANSIT = 0.03;

    // Each worker's performance.now() counts from its own start, and is rounded down from there.
    const threads = [0, 20.37, 40.71].map((startedAt, slot) => ({
      slot: slot,
      startedAt: startedAt,
      clockFloor: 0,
      clockOffset: 0,
      lastTime: 0,
    }));

    let realTime = 1_000;
    let thread;

    sinon
      .stub(performance, "now")
      .callsFake(() => Math.floor((realTime - thread.startedAt) / GRID) * GRID);

    const runIn = (nextThread, fun) => {
      thread = nextThread;
      Threads.ownSlot = thread.slot;
      ERTS.clockFloor = thread.clockFloor;
      ERTS.clockOffset = thread.clockOffset;

      const result = fun();
      const time = ERTS.monotonicTime();

      assert.isAtLeast(time, thread.lastTime);
      assert.closeTo(time, realTime, GRID);

      thread.lastTime = time;
      thread.clockFloor = ERTS.clockFloor;
      thread.clockOffset = ERTS.clockOffset;

      return result;
    };

    // As the connect message does.
    for (const worker of threads.slice(1)) {
      const {now, pageNow} = runIn(threads[0], () => Threads.times());
      realTime += TRANSIT;

      runIn(worker, () => {
        ERTS.clockOffset = pageNow - performance.now();
        Threads.catchUp({now: now, pageNow: pageNow});
      });

      realTime += 0.31;
    }

    for (let i = 0; i < 3_000; i++) {
      // Every ordered pair of threads takes its turn.
      const sender = threads[i % 3];
      const receiver = threads[(i + 1 + (Math.floor(i / 3) % 2)) % 3];

      const times = runIn(sender, () => Threads.times());
      realTime += TRANSIT;

      runIn(receiver, () => {
        Threads.catchUp(times);
        assert.isAtLeast(ERTS.monotonicTime(), times.now);
      });

      realTime += 0.31;
    }

    assert.strictEqual(threads[0].clockOffset, 0);
  });

  it("two slots of one thread talk over their channel in both directions", async () => {
    const {port1, port2} = new MessageChannel();
    Threads.connect(0, 3, port1);
    Threads.connect(3, 0, port2);

    const handler = Threads.handlers.message;

    Threads.handlers.message = (body, peerSlot, slot) => {
      handler(body, peerSlot, slot);

      if (body.name === "b") {
        Threads.post(peerSlot, message("c"), slot);
      }
    };

    Threads.post(3, spawn("a"));
    Threads.post(3, message("b"));
    await waitUntil(() => handled.length === 3);

    assert.deepStrictEqual(handled, [
      [3, 0, "a"],
      [3, 0, "b"],
      [0, 3, "c"],
    ]);
  });

  describe("requestStart()", () => {
    const originalWorkerPool = ERTS.workerPool;

    beforeEach(() => {
      ERTS.workerPool = {startSlot: sinon.spy()};
    });

    afterEach(() => {
      ERTS.workerPool = originalWorkerPool;
    });

    it("starts the slot at once on the page", () => {
      Threads.requestStart(2);

      sinon.assert.calledOnceWithExactly(ERTS.workerPool.startSlot, 2);
    });

    it("asks the page's own slot for it on an adopted slot", async () => {
      const page = connectPeer(0, 3);
      runOnSlot(3, () => Threads.requestStart(2));
      const [envelope] = await page.receive(1);

      assert.deepStrictEqual(envelope.body, {type: "start", slot: 2});
      sinon.assert.notCalled(ERTS.workerPool.startSlot);
    });

    it("asks the page for it in a worker", async () => {
      Threads.ownSlot = 1;
      const page = connectPeer(0, 1);
      Threads.requestStart(2);
      const [envelope] = await page.receive(1);

      assert.deepStrictEqual(envelope.body, {type: "start", slot: 2});
      sinon.assert.notCalled(ERTS.workerPool.startSlot);
    });

    it("does nothing for a started slot and for the page's own", async () => {
      Threads.ownSlot = 1;
      Threads.slotStates.set(2, "starting");
      const page = connectPeer(0, 1);

      Threads.requestStart(0);
      Threads.requestStart(2);
      await waitForEventLoop();

      assert.lengthOf(page.received, 0);
    });
  });

  describe("reset()", () => {
    it("closes the channels and forgets the counts", async () => {
      const peer = connectPeer(1);
      Threads.nextSpawnSlot = 1;
      Threads.ownSlot = 2;
      Threads.slotStates.set(1, "ready");
      Threads.makeEntry({});
      Threads.tick();
      await peer.send(message("a"), {spawns: [[pair(1, 3), 5]]});

      Threads.reset();

      assert.strictEqual(Threads.clock, 0);
      assert.isNull(Threads.nextSpawnSlot);
      assert.strictEqual(Threads.ownSlot, 0);
      assert.strictEqual(Threads.slotStates.size, 0);
      assert.throws(() => Threads.post(1, message("b")), TypeError);

      const newPeer = connectPeer(1);
      Threads.post(1, message("c"));
      const [envelope] = await newPeer.receive(1);

      assert.deepStrictEqual(envelope.knows, {entries: [], spawns: []});
    });
  });

  describe("restore()", () => {
    it("makes a new thread wait only for the entries after the snapshot", async () => {
      Threads.clock = 7;
      Threads.slotStates.set(1, "ready");
      Threads.makeEntry({});
      Threads.makeEntry({});
      const snapshot = Threads.snapshot();

      // Plays the new thread.
      becomeThread(2);
      Threads.restore(snapshot);

      assert.strictEqual(Threads.clock, 7);
      assert.deepStrictEqual(Threads.slotStates, new Map([[1, "ready"]]));

      const peer0 = connectPeer(0, 2);
      const peer1 = connectPeer(1, 2);

      await peer1.send(message("a"), {entries: [[0, 2]]});
      await peer1.send(message("b"), {entries: [[0, 3]]});
      await peer0.send(entry(0, 2, "c"));
      assert.deepStrictEqual(handledNames(), ["a"]);

      await peer0.send(entry(0, 3, "d"));
      assert.deepStrictEqual(handledNames(), ["a", "d", "b"]);
    });

    it("makes a new thread tell the others of the spawns before the snapshot", async () => {
      const pagePeer = connectPeer(1);
      await pagePeer.send(message("a"), {spawns: [[pair(1, 2), 1]]});
      const snapshot = Threads.snapshot();

      // Plays the new thread.
      becomeThread(3);
      Threads.restore(snapshot);

      const peer = connectPeer(2, 3);
      Threads.post(2, message("b"));
      const [envelope] = await peer.receive(1);

      assert.deepStrictEqual(envelope.knows.spawns, [[pair(1, 2), 1]]);
    });
  });

  describe("snapshot()", () => {
    it("doesn't change with the thread", () => {
      const snapshot = Threads.snapshot();

      Threads.slotStates.set(1, "ready");
      Threads.makeEntry({});
      ProcessStatus.apply({started: [3], ended: [], spawnCounts: [[0, 1]]});

      assert.deepStrictEqual(snapshot, {
        clock: 0,
        entryCounts: new Map(),
        processStatus: {live: new Set(), spawnCounts: new Map()},
        slotStates: new Map(),
        spawnCounts: new Map(),
      });
    });
  });

  describe("takeSpawnSlot()", () => {
    it("returns the slot set for the next spawn, once", () => {
      Threads.nextSpawnSlot = 2;

      assert.strictEqual(Threads.takeSpawnSlot(), 2);
      assert.strictEqual(Threads.takeSpawnSlot(), 0);
    });

    it("returns the acting slot when none is set", () => {
      let slot;

      runOnSlot(3, () => {
        slot = Threads.takeSpawnSlot();
      });

      assert.strictEqual(slot, 3);
    });
  });

  describe("tick()", () => {
    it("gives the monotonic time in whole microseconds", () => {
      sinon.stub(performance, "now").returns(200.0019);
      ERTS.clockOffset = 30;

      assert.strictEqual(Threads.tick(), 230_001);
      assert.strictEqual(Threads.clock, 230_001);
    });

    it("goes up by one when the time hasn't moved", () => {
      sinon.stub(performance, "now").returns(200);

      assert.strictEqual(Threads.tick(), 200_000);
      assert.strictEqual(Threads.tick(), 200_001);
    });

    it("is above the clock of an envelope that arrived", async () => {
      const peer = connectPeer(1);
      await peer.send(message("a"), {clock: 1e15});

      assert.strictEqual(Threads.tick(), 1e15 + 1);
    });
  });

  describe("uniqueInteger()", () => {
    it("is the clock and the thread's own slot", () => {
      sinon.stub(performance, "now").returns(200);
      Threads.ownSlot = 3;

      assert.strictEqual(Threads.uniqueInteger(), 200_000n * 256n + 3n);
      assert.strictEqual(Threads.uniqueInteger(), 200_001n * 256n + 3n);
    });

    it("differs between threads that haven't talked", () => {
      sinon.stub(performance, "now").returns(200);

      const integers = [0, 1, 255].flatMap((slot) => {
        becomeThread(slot);

        return [Threads.uniqueInteger(), Threads.uniqueInteger()];
      });

      assert.strictEqual(new Set(integers).size, 6);
    });

    it("is above every one that the sender of a message had made", async () => {
      sinon.stub(performance, "now").returns(200);

      // Plays the sender, whose slot is higher.
      Threads.ownSlot = 255;
      Threads.clock = 1e12;
      const sent = Threads.uniqueInteger();
      const clock = Threads.clock;
      Threads.reset();

      const peer = connectPeer(255);
      assert.isBelow(Number(Threads.uniqueInteger()), Number(sent));

      await peer.send(message("a"), {clock: clock});
      assert.isTrue(Threads.uniqueInteger() > sent);
    });

    it("is exact past the safe integers", () => {
      Threads.clock = 2 ** 50;
      Threads.ownSlot = 1;

      assert.strictEqual(Threads.uniqueInteger(), (2n ** 50n + 1n) * 256n + 1n);
    });
  });
});
