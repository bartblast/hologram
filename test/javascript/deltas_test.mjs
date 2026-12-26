"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Clock from "../../assets/js/clock.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import DropDigest from "../../assets/js/drop_digest.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";

defineRuntimeGlobals();

describe("Deltas", () => {
  let originalSync;

  const PROJECT = "MyApp.Project";
  const TASK = "MyApp.Task";

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        [PROJECT]: {
          attributes: {id: "id", name: "string"},
          relationships: {
            owner: {toMany: false, type: "MyApp.User"},
            tasks: {toMany: true, type: TASK},
          },
          serverOnly: [],
        },
        [TASK]: {
          attributes: {
            done: "boolean",
            id: "id",
            note: "string",
            position: "integer",
            title: "string",
          },
          inverses: {
            owners: {
              forward: "tasks",
              reference: false,
              sort: [],
              toMany: true,
              type: PROJECT,
            },
          },
          relationships: {},
          serverOnly: [],
        },
      },
    };

    Clock.reset();
    Deltas.reset();
    LocalDatabase.reset();
    Model.reset();
    Overlay.reset();
  });

  afterEach(() => {
    Overlay.reset();

    globalThis.Hologram.sync = originalSync;
  });

  describe("apply() - put_entity", () => {
    it("files the row under its type and id", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });

      const row = LocalDatabase.getRow(TASK, "t1");

      assert.equal(row.id, "t1");
      assert.equal(row.title, "Draft copy");
      assert.isFalse(row.done);
    });

    it("files the row's revisions beside its attributes", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [
            {
              done: false,
              id: "t1",
              title: "Draft copy",
              $revisions: {title: 3},
            },
          ],
        },
      });

      assert.deepEqual(LocalDatabase.getRow(TASK, "t1").$revisions, {title: 3});
    });

    it("records the target ids a to-many relationship names as facts", () => {
      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
        },
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t1", "t2"]),
      );
    });

    // An inverse of a to-many is held as the ids the server read for the row, kept current by the
    // edges it reports for them - so it is filed the way a to-many's ids are.
    it("records the ids an inverse of a to-many names as facts", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [{id: "t1", owners: ["p1", "p2"], title: "Draft"}],
        },
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(TASK, "owners", "t1"),
        new Set(["p1", "p2"]),
      );

      assert.notProperty(LocalDatabase.baseRow(TASK, "t1"), "owners");
    });

    // The pot is flat: what a row states about a relationship lives in the facts, so a row left
    // holding its own target ids would be answered from two places that can disagree.
    it("keeps the relationship out of the filed row", () => {
      Deltas.apply({
        put_entity: {[PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}]},
      });

      assert.deepEqual(LocalDatabase.getRow(PROJECT, "p1"), {
        id: "p1",
        name: "Website",
        name$sort: "website",
      });
    });

    // A server of a later build can name an inverse this bundle doesn't have.
    it("passes over a set under a name the model doesn't have", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{holders: ["p1"], id: "t1", owners: ["p2"]}]},
      });

      assert.notProperty(LocalDatabase.baseRow(TASK, "t1"), "holders");
      assert.isFalse(LocalDatabase.hasFacts(TASK, "holders", "t1"));

      assert.deepStrictEqual(
        LocalDatabase.baseTargetIds(TASK, "owners", "t1"),
        new Set(["p2"]),
      );
    });

    it("keeps a list the framework sends and a field of no known name that isn't a list", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{$list: ["a"], id: "t1", other: "b"}]},
      });

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.deepStrictEqual(row.$list, ["a"]);
      assert.equal(row.other, "b");
    });

    it("replaces the target set a repeated row states", () => {
      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
        },
      });

      Deltas.apply({
        put_entity: {[PROJECT]: [{id: "p1", name: "Website", tasks: ["t2"]}]},
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t2"]),
      );
    });

    // What the keys themselves are is Model.computeSortKeys's, and its own tests say so - what a
    // filed row proves is that filing asks for them at all.
    it("files a sort key beside the string attribute it derives from", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Łódź"}]},
      });

      assert.equal(LocalDatabase.getRow(TASK, "t1").title$sort, "lodz");
    });

    it("files every row of every type a frame carries", () => {
      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Website"}],
          [TASK]: [
            {done: false, id: "t1", title: "Draft copy"},
            {done: false, id: "t2", title: "Ship it"},
          ],
        },
      });

      assert.equal(LocalDatabase.getRow(PROJECT, "p1").name, "Website");
      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Draft copy");
      assert.equal(LocalDatabase.getRow(TASK, "t2").title, "Ship it");
    });
  });

  describe("apply() - rows a page carried", () => {
    const carry = (rows) =>
      Deltas.apply({put_entity: {[TASK]: rows}}, {insertOnly: true});

    it("files a row the client does not hold", () => {
      carry([{done: false, id: "t1", title: "Draft copy"}]);

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Draft copy");
    });

    // What a page carries can be OLDER than what the client holds: a page rendered at one moment
    // lands after the stream delivered a later change to the same row, and overwriting would put
    // back a value nothing will correct.
    it("leaves a row the client already holds alone", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [{done: false, id: "t1", title: "from the stream"}],
        },
      });

      carry([{done: false, id: "t1", title: "from the page"}]);

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "from the stream");
    });

    it("files the rows the client lacks and no others", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [{done: false, id: "t1", title: "from the stream"}],
        },
      });

      carry([
        {done: false, id: "t1", title: "from the page"},
        {done: false, id: "t2", title: "new to the client"},
      ]);

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "from the stream");
      assert.equal(LocalDatabase.getRow(TASK, "t2").title, "new to the client");
    });

    it("remembers what it filed as unconfirmed by the stream", () => {
      carry([{done: false, id: "t1", title: "Draft copy"}]);

      assert.deepEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);
    });

    it("remembers nothing for a row it left alone", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [{done: false, id: "t1", title: "from the stream"}],
        },
      });

      carry([{done: false, id: "t1", title: "from the page"}]);

      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    // Once the stream delivers it, it is no longer a row the client has only because a page said
    // so - and no longer one the completeness marker should take away.
    it("forgets a carried row the stream then delivers", () => {
      carry([{done: false, id: "t1", title: "from the page"}]);

      Deltas.apply({
        put_entity: {
          [TASK]: [{done: false, id: "t1", title: "from the stream"}],
        },
      });

      assert.deepEqual(LocalDatabase.carriedEntries(), []);
      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "from the stream");
    });

    it("files the relationship facts of a row it files", () => {
      Deltas.apply(
        {put_entity: {[PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}]}},
        {insertOnly: true},
      );

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t1"]),
      );
    });

    it("derives sort keys the way the stream's rows get them", () => {
      carry([{done: false, id: "t1", title: "Łódź"}]);

      assert.equal(LocalDatabase.getRow(TASK, "t1").title$sort, "lodz");
    });
  });

  describe("apply() - big integers", () => {
    it("holds an integer that arrives as text as a BigInt", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{id: "t1", position: "9007199254740993"}]},
      });

      assert.strictEqual(
        LocalDatabase.getRow(TASK, "t1").position,
        9007199254740993n,
      );
    });

    it("leaves an integer that arrives as a number a Number", () => {
      Deltas.apply({put_entity: {[TASK]: [{id: "t1", position: 42}]}});

      assert.strictEqual(LocalDatabase.getRow(TASK, "t1").position, 42);
    });

    it("leaves text in a string attribute as it is", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{id: "t1", title: "9007199254740993"}]},
      });

      assert.strictEqual(
        LocalDatabase.getRow(TASK, "t1").title,
        "9007199254740993",
      );
    });

    it("holds a patched integer that arrives as text as a BigInt", () => {
      Deltas.apply({put_entity: {[TASK]: [{id: "t1", position: 1}]}});

      Deltas.apply({
        patch_entity: {[TASK]: [{id: "t1", position: "-9007199254740993"}]},
      });

      assert.strictEqual(
        LocalDatabase.getRow(TASK, "t1").position,
        -9007199254740993n,
      );
    });

    it("keeps a held BigInt a patch doesn't name", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{id: "t1", position: "9007199254740993"}]},
      });

      Deltas.apply({patch_entity: {[TASK]: [{id: "t1", title: "Ship it"}]}});

      assert.strictEqual(
        LocalDatabase.getRow(TASK, "t1").position,
        9007199254740993n,
      );
    });
  });

  describe("apply() - patch_entity", () => {
    beforeEach(() => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });
    });

    it("writes the attributes the patch names", () => {
      Deltas.apply({patch_entity: {[TASK]: [{id: "t1", title: "Ship it"}]}});

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Ship it");
    });

    it("leaves the attributes the patch does not name", () => {
      Deltas.apply({patch_entity: {[TASK]: [{id: "t1", title: "Ship it"}]}});

      assert.isFalse(LocalDatabase.getRow(TASK, "t1").done);
    });

    it("computes the sort key again from the value that moved", () => {
      Deltas.apply({patch_entity: {[TASK]: [{id: "t1", title: "Zürich"}]}});

      assert.equal(LocalDatabase.getRow(TASK, "t1").title$sort, "zurich");
    });

    // A patch is a bag of attributes, and the row it merges into is the FILED one, whose
    // relationships were split out into the facts when it was filed - so a patch carries nothing
    // that could restate a target set, however many edges ride in the same frame.
    it("leaves the row's relationship facts alone", () => {
      Deltas.apply({
        put_entity: {[PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}]},
      });

      Deltas.apply({patch_entity: {[PROJECT]: [{id: "p1", name: "Intranet"}]}});

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t1"]),
      );
    });

    it("writes the patch's revisions over the row's and leaves the rest", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [
            {
              done: false,
              id: "t1",
              title: "Draft copy",
              $revisions: {done: 1, title: 1},
            },
          ],
        },
      });

      Deltas.apply({
        patch_entity: {
          [TASK]: [{id: "t1", title: "Ship it", $revisions: {title: 2}}],
        },
      });

      assert.deepEqual(LocalDatabase.getRow(TASK, "t1").$revisions, {
        done: 1,
        title: 2,
      });
    });

    it("replaces the row's verdicts with a patch's and keeps its revisions", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [
            {
              done: false,
              id: "t1",
              title: "Draft copy",
              $revisions: {done: 1, title: 1},
              $verdicts: {"delete:aa": true, "update:bb": true},
            },
          ],
        },
      });

      Deltas.apply({
        patch_entity: {
          [TASK]: [{id: "t1", $revisions: {}, $verdicts: {"delete:aa": false}}],
        },
      });

      const row = LocalDatabase.getRow(TASK, "t1");

      assert.deepEqual(row.$verdicts, {"delete:aa": false});
      assert.deepEqual(row.$revisions, {done: 1, title: 1});
    });

    it("leaves the map alone for a patch carrying no revisions", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [
            {
              done: false,
              id: "t1",
              title: "Draft copy",
              $revisions: {done: 1, title: 1},
            },
          ],
        },
      });

      Deltas.apply({patch_entity: {[TASK]: [{id: "t1", title: "Ship it"}]}});

      assert.deepEqual(LocalDatabase.getRow(TASK, "t1").$revisions, {
        done: 1,
        title: 1,
      });
    });

    it("passes over a set under a name the model doesn't have", () => {
      Deltas.apply({
        patch_entity: {
          [TASK]: [{holders: ["p1"], id: "t1", title: "Ship it"}],
        },
      });

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(row.title, "Ship it");
      assert.notProperty(row, "holders");
      assert.isFalse(LocalDatabase.hasFacts(TASK, "holders", "t1"));
    });

    // A patch names a row the client was told about, so one it does not hold is one it has been
    // told to let go of - filing the changes alone would leave a row with holes.
    it("passes over a row the client does not hold", () => {
      Deltas.apply({patch_entity: {[TASK]: [{id: "t9", title: "Ship it"}]}});

      assert.isNull(LocalDatabase.getRow(TASK, "t9"));
    });
  });

  describe("apply() - the clock's receive rule", () => {
    // Frozen, so every expectation below is this millisecond's stamp rather than whatever the
    // machine's clock reads between the revision being written and the stamp being taken.
    const nowMs = 1_756_100_000_123;

    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(nowMs);
    });

    afterEach(() => {
      timers.restore();
    });

    it("advances past every revision a put carries", () => {
      Deltas.apply({
        put_entity: {
          [TASK]: [
            {
              done: false,
              id: "t1",
              title: "Draft copy",
              $revisions: {
                done: nowMs * 1000 + 5000,
                title: nowMs * 1000 + 9000,
              },
            },
          ],
        },
      });

      assert.equal(Clock.stamp(), nowMs * 1000 + 9001);
    });

    it("advances past every revision a patch carries", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });

      Deltas.apply({
        patch_entity: {
          [TASK]: [
            {
              id: "t1",
              title: "Ship it",
              $revisions: {title: nowMs * 1000 + 7000},
            },
          ],
        },
      });

      assert.equal(Clock.stamp(), nowMs * 1000 + 7001);
    });

    // The rule is about what arrived, not about what was kept. Neither this case nor the carried
    // one below can reach a base_revisions today - the client either lacks the row or holds a filed
    // copy whose own revisions it observed - so what these two pin is the placement, not a bug they
    // would otherwise let through.
    it("advances past the revisions of a patch for a row it does not hold", () => {
      Deltas.apply({
        patch_entity: {
          [TASK]: [
            {
              id: "t9",
              title: "Ship it",
              $revisions: {title: nowMs * 1000 + 3000},
            },
          ],
        },
      });

      assert.equal(Clock.stamp(), nowMs * 1000 + 3001);
    });

    it("advances past the revisions of a carried row it leaves alone", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });

      Deltas.apply(
        {
          put_entity: {
            [TASK]: [
              {
                done: false,
                id: "t1",
                title: "Carried copy",
                $revisions: {title: nowMs * 1000 + 4000},
              },
            ],
          },
        },
        {insertOnly: true},
      );

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Draft copy");
      assert.equal(Clock.stamp(), nowMs * 1000 + 4001);
    });

    it("leaves the clock alone for a row carrying no revisions", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });

      assert.equal(Clock.stamp(), nowMs * 1000);
    });
  });

  // A frame is a statement about the SERVER's row, so what ingest asks is what the server last
  // said - never what this client has written and not yet sent. Reading the folded row instead
  // would let a frame file a row into the base on the strength of a create the server has never
  // seen.
  describe("apply() - against a row that is only a pending write", () => {
    beforeEach(() => {
      const batch = new Batch("cid");

      batch.append({
        entity_id: "t9",
        entity_type: TASK,
        new_data: {done: false, title: "Mine, unsent"},
        op: "create",
        stamp: 1000,
      });

      Overlay.push(batch);
    });

    it("passes a patch over, as it does for any row the server has not sent", () => {
      Deltas.apply({patch_entity: {[TASK]: [{id: "t9", title: "Ship it"}]}});

      assert.isNull(LocalDatabase.baseRow(TASK, "t9"));
      assert.equal(LocalDatabase.getRow(TASK, "t9").title, "Mine, unsent");
    });

    it("files a carried row, which the client does not yet hold from the server", () => {
      Deltas.apply(
        {
          put_entity: {
            [TASK]: [{done: true, id: "t9", title: "From the page"}],
          },
        },
        {insertOnly: true},
      );

      assert.equal(LocalDatabase.baseRow(TASK, "t9").title, "From the page");
    });
  });

  describe("apply() - unsync_entity", () => {
    it("drops the row", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });

      Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
    });

    it("drops the row's relationship facts with it", () => {
      Deltas.apply({
        put_entity: {[PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}]},
      });

      Deltas.apply({unsync_entity: {[PROJECT]: ["p1"]}});

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(),
      );
    });

    // The answer to a batch of this client's can file a pair after the server read the pairs it
    // tells with this drop, so the frame says nothing of it.
    describe("a pair naming the row, filed under a row still held", () => {
      beforeEach(() => {
        Deltas.apply({
          put_entity: {
            [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
            [TASK]: [
              {done: false, id: "t1", owners: ["p1"], title: "One"},
              {done: false, id: "t2", owners: ["p1"], title: "Two"},
            ],
          },
        });
      });

      it("takes the pair and leaves one naming another row", () => {
        Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t2"]),
        );
      });

      it("takes the inverse pair when the source leaves", () => {
        Deltas.apply({unsync_entity: {[PROJECT]: ["p1"]}});

        assert.deepEqual(
          LocalDatabase.baseTargetIds(TASK, "owners", "t1"),
          new Set(),
        );
      });

      // Naming the holder as written would have the frame's number land its pending writes.
      it("queues the pair for the stored set without writing the holder", () => {
        const written = Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t1"], type: PROJECT},
        ]);

        assert.deepEqual(written, new Set([`${TASK} t1`]));
      });
    });

    // A first fill's set can name a row of a type read later that never reached the client, which
    // the server then tells it to drop by id.
    describe("a pair naming a row it doesn't hold", () => {
      beforeEach(() => {
        Deltas.apply({
          put_entity: {
            [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}],
            [TASK]: [{done: false, id: "t1", owners: ["p1"], title: "One"}],
          },
        });

        LocalDatabase.addFact(PROJECT, "tasks", "p1", "t3");
      });

      it("takes the pair out of the set", () => {
        Deltas.apply({unsync_entity: {[TASK]: ["t3"]}});

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1"]),
        );
      });

      it("queues the pair to be taken out of the stored set", () => {
        Deltas.apply({unsync_entity: {[TASK]: ["t3"]}});

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t3"], type: PROJECT},
        ]);
      });
    });
  });

  describe("apply() - unsync_hashed", () => {
    const SALT = "q3Vx";

    const hashedDrop = (type, ids, salt = SALT) => ({
      unsync_hashed: {
        [type]: [{digests: ids.map((id) => DropDigest.digest(salt, id)), salt}],
      },
    });

    beforeEach(() => {
      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
          [TASK]: [
            {done: false, id: "t1", owners: ["p1"], title: "Draft copy"},
            {done: false, id: "t2", owners: ["p1"], title: "Review copy"},
          ],
        },
      });
    });

    it("drops a held row whose id hashes to one it was sent", () => {
      Deltas.apply(hashedDrop(TASK, ["t1"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      assert.isNotNull(LocalDatabase.getRow(TASK, "t2"));
    });

    it("drops nothing for a digest no held row has", () => {
      Deltas.apply(hashedDrop(TASK, ["t9"]));

      assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
      assert.isNotNull(LocalDatabase.getRow(TASK, "t2"));
    });

    it("drops nothing for a digest under another salt", () => {
      const deltas = hashedDrop(TASK, ["t1"], "other");
      deltas.unsync_hashed[TASK][0].salt = SALT;

      Deltas.apply(deltas);

      assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
    });

    it("drops nothing for a type it holds no row of", () => {
      Deltas.apply(hashedDrop("MyApp.User", ["t1"]));

      assert.isNotNull(LocalDatabase.getRow(TASK, "t1"));
    });

    it("takes the row out of the sets of the rows it still holds", () => {
      Deltas.apply(hashedDrop(TASK, ["t1"]));

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t2"]),
      );
    });

    it("takes the row out of the inverse sets of the rows it still holds", () => {
      Deltas.apply(hashedDrop(PROJECT, ["p1"]));

      assert.deepEqual(
        LocalDatabase.getTargetIds(TASK, "owners", "t1"),
        new Set(),
      );
    });

    it("answers the rows it dropped and the rows whose sets it changed as written", () => {
      const written = Deltas.apply(hashedDrop(TASK, ["t1"]));

      assert.deepEqual(written, new Set([`${TASK} t1`, `${PROJECT} p1`]));
    });

    it("answers the row whose inverse set it changed as written", () => {
      const written = Deltas.apply(hashedDrop(PROJECT, ["p1"]));

      assert.deepEqual(
        written,
        new Set([`${PROJECT} p1`, `${TASK} t1`, `${TASK} t2`]),
      );
    });

    // A page's rows are never stored, so the change to one's set isn't written.
    it("answers no row a page carried whose set it changed as written", () => {
      LocalDatabase.markCarried(PROJECT, "p1");

      const written = Deltas.apply(hashedDrop(TASK, ["t1"]));

      assert.deepEqual(written, new Set([`${TASK} t1`]));
      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t2"]),
      );
    });

    // Every frame of one catch-up hashes under its salt, so the digests are worked out once.
    it("drops a row a later frame of the same catch-up names", () => {
      Deltas.apply(hashedDrop(TASK, ["t9"]));
      Deltas.apply(hashedDrop(TASK, ["t2"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t2"));
    });

    // A row the client's own write filed when its answer came, which nothing the stream sent
    // filed.
    it("drops a row filed after the catch-up's digests of its type were worked out", () => {
      Deltas.apply(hashedDrop(TASK, ["t9"]));

      LocalDatabase.putRow(TASK, {done: false, id: "t3", title: "Ship copy"});

      Deltas.apply(hashedDrop(TASK, ["t3"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t3"));
    });

    it("drops a row a page carried after the catch-up's digests of its type were worked out", () => {
      Deltas.apply(hashedDrop(TASK, ["t9"]));

      Deltas.apply(
        {put_entity: {[TASK]: [{done: false, id: "t3", title: "Ship copy"}]}},
        {insertOnly: true},
      );

      Deltas.apply(hashedDrop(TASK, ["t3"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t3"));
    });

    it("drops nothing for a row a frame of the same catch-up already dropped", () => {
      Deltas.apply(hashedDrop(TASK, ["t9"]));

      Deltas.apply({
        unsync_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t1"}],
        },
        unsync_entity: {[TASK]: ["t1"]},
      });

      const written = Deltas.apply(hashedDrop(TASK, ["t1"]));

      assert.deepEqual(written, new Set());
    });

    it("answers nothing written when it drops nothing", () => {
      const written = Deltas.apply(hashedDrop(TASK, ["t9"]));

      assert.deepEqual(written, new Set());
    });

    // A stream cut inside a batch or a catch-up can leave a pair naming a row that never arrived.
    describe("a pair naming a row it doesn't hold", () => {
      beforeEach(() => {
        LocalDatabase.addFact(PROJECT, "tasks", "p1", "t3");
      });

      it("takes the pair out of the set", () => {
        Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2"]),
        );
      });

      // The row held here can come from a page older than its stored record.
      it("answers no row as written", () => {
        const written = Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(written, new Set());
      });

      it("queues the pair to be taken out of the stored set", () => {
        Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t3"], type: PROJECT},
        ]);
      });

      it("takes a pair filed after the catch-up's digests of its type were worked out", () => {
        Deltas.apply(hashedDrop(TASK, ["t9"]));

        LocalDatabase.addFact(PROJECT, "tasks", "p1", "t4");

        Deltas.apply(hashedDrop(TASK, ["t4"]));

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2", "t3"]),
        );
      });

      it("leaves the pair for a digest naming another id", () => {
        Deltas.apply(hashedDrop(TASK, ["t9"]));

        assert.isTrue(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1").has("t3"),
        );
      });
    });

    // A page's set is kept by a restore whose place isn't past the page's render, and the pair
    // stays in the stored copy.
    describe("a pair only the stored copy of a set names", () => {
      const storedProject = {
        facts: {tasks: ["t1", "t2", "t3"]},
        id: "p1",
        row: {id: "p1", name: "Website"},
        type: PROJECT,
      };

      beforeEach(() => {
        LocalDatabase.noteCarriedPoint("100", "digest-1");
        LocalDatabase.restore(
          [storedProject],
          null,
          "100.7.1700000000000000.digest-1.p0.t0",
          true,
          "digest-1",
        );
      });

      it("takes the pair out of the stored set", () => {
        Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t3"], type: PROJECT},
        ]);
      });

      // The row held here can be older than the stored one.
      it("doesn't write the holder over its stored record", () => {
        const written = Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(written, new Set());
      });

      it("takes the pair out once", () => {
        Deltas.apply(hashedDrop(TASK, ["t3"]));
        Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), []);
      });

      it("takes nothing out once a frame restated the set", () => {
        Deltas.apply({
          put_entity: {
            [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
          },
        });

        Deltas.apply(hashedDrop(TASK, ["t3"]));

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), []);
      });

      // A tab that doesn't store frames never takes them, and the pair can be told again since.
      it("forgets what the frame before took out when the next one is applied", () => {
        Deltas.apply(hashedDrop(TASK, ["t3"]));
        Deltas.apply({put_entity: {[TASK]: [{id: "t3", title: "Back"}]}});

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), []);
      });
    });

    it("walks no pairs for a digest of a row it already dropped", () => {
      Deltas.apply(hashedDrop(TASK, ["t1"]));

      const deleteFactsNaming = sinon.spy(LocalDatabase, "deleteFactsNaming");

      try {
        Deltas.apply(hashedDrop(TASK, ["t1"]));

        assert.equal(deleteFactsNaming.callCount, 0);
      } finally {
        deleteFactsNaming.restore();
      }
    });

    it("drops a row filed again after it was dropped", () => {
      Deltas.apply(hashedDrop(TASK, ["t1"]));

      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Back"}]},
      });

      Deltas.apply(hashedDrop(TASK, ["t1"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
    });

    // New rules can give the model an inverse, which is a set that can name the type.
    it("reads every id again when the model was read afresh", () => {
      const heldOrNamedIds = sinon.spy(LocalDatabase, "heldOrNamedIds");

      try {
        Deltas.apply(hashedDrop(TASK, ["t9"]));
        Model.reset();
        Deltas.apply(hashedDrop(TASK, ["t8"]));

        assert.equal(heldOrNamedIds.callCount, 2);
      } finally {
        heldOrNamedIds.restore();
      }
    });

    it("doesn't read every id again when nothing was filed since", () => {
      const heldOrNamedIds = sinon.spy(LocalDatabase, "heldOrNamedIds");

      try {
        Deltas.apply(hashedDrop(TASK, ["t9"]));
        Deltas.apply(hashedDrop(TASK, ["t8"]));

        assert.equal(heldOrNamedIds.callCount, 1);
      } finally {
        heldOrNamedIds.restore();
      }
    });
  });

  describe("apply() - keep_hashed", () => {
    const SALT = "q3Vx";

    const keepList = (type, ids) => ({
      keep_hashed: {
        [type]: [
          {digests: ids.map((id) => DropDigest.digest(SALT, id)), salt: SALT},
        ],
      },
    });

    beforeEach(() => {
      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
          [TASK]: [
            {done: false, id: "t1", owners: ["p1"], title: "Draft copy"},
            {done: false, id: "t2", owners: ["p1"], title: "Review copy"},
          ],
        },
      });
    });

    it("keeps the held rows of the type it lists and drops the rest", () => {
      Deltas.apply(keepList(TASK, ["t2", "t9"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      assert.isNotNull(LocalDatabase.getRow(TASK, "t2"));
    });

    it("drops every held row of a type it lists with no digests", () => {
      Deltas.apply(keepList(TASK, []));

      assert.isNull(LocalDatabase.getRow(TASK, "t1"));
      assert.isNull(LocalDatabase.getRow(TASK, "t2"));

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(),
      );
    });

    it("leaves the rows of other types alone", () => {
      Deltas.apply(keepList(TASK, []));

      assert.isNotNull(LocalDatabase.getRow(PROJECT, "p1"));
    });

    it("takes a row it drops out of the sets of the rows it still holds", () => {
      Deltas.apply(keepList(TASK, ["t2"]));

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t2"]),
      );
    });

    // The catch-up's digests of the type were worked out before the row was filed.
    it("judges a row filed after the catch-up's digests of its type were worked out", () => {
      Deltas.apply({
        unsync_hashed: {
          [TASK]: [{digests: [DropDigest.digest(SALT, "t9")], salt: SALT}],
        },
      });

      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t3", title: "Ship copy"}]},
      });

      Deltas.apply(keepList(TASK, ["t1", "t2"]));

      assert.isNull(LocalDatabase.getRow(TASK, "t3"));
    });

    it("answers the rows it dropped and the rows whose sets it changed as written", () => {
      const written = Deltas.apply(keepList(TASK, ["t2"]));

      assert.deepEqual(written, new Set([`${TASK} t1`, `${PROJECT} p1`]));
    });

    // A stream cut inside a batch or a catch-up can leave a pair naming a row that never arrived.
    describe("a pair naming a row it doesn't hold", () => {
      beforeEach(() => {
        LocalDatabase.addFact(PROJECT, "tasks", "p1", "t3");
      });

      it("takes the pair when the list leaves the row out", () => {
        Deltas.apply(keepList(TASK, ["t1", "t2"]));

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2"]),
        );
      });

      it("keeps the pair when the list names the row", () => {
        Deltas.apply(keepList(TASK, ["t1", "t2", "t3"]));

        assert.deepEqual(
          LocalDatabase.baseTargetIds(PROJECT, "tasks", "p1"),
          new Set(["t1", "t2", "t3"]),
        );
      });

      it("answers no row as written", () => {
        const written = Deltas.apply(keepList(TASK, ["t1", "t2"]));

        assert.deepEqual(written, new Set());
      });

      it("queues the pair to be taken out of the stored set", () => {
        Deltas.apply(keepList(TASK, ["t1", "t2"]));

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t3"], type: PROJECT},
        ]);
      });

      it("takes a pair only the stored set names when the list leaves its row out", () => {
        LocalDatabase.deleteFact(PROJECT, "tasks", "p1", "t3");
        LocalDatabase.noteCarriedPoint("100", "digest-1");

        LocalDatabase.restore(
          [
            {
              facts: {tasks: ["t1", "t2", "t3"]},
              id: "p1",
              row: {id: "p1", name: "Website"},
              type: PROJECT,
            },
          ],
          null,
          "100.7.1700000000000000.digest-1.p0.t0",
          true,
          "digest-1",
        );

        Deltas.apply(keepList(TASK, ["t1", "t2"]));

        assert.deepEqual(LocalDatabase.takeStoredFactRemovals(), [
          {id: "p1", relationship: "tasks", targetIds: ["t3"], type: PROJECT},
        ]);
      });
    });
  });

  describe("apply() - put_relationship", () => {
    it("records the pair", () => {
      Deltas.apply({
        put_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t3"}],
        },
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t3"]),
      );
    });

    it("keeps the pairs the source already had", () => {
      Deltas.apply({
        put_entity: {[PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}]},
      });

      Deltas.apply({
        put_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t3"}],
        },
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t1", "t3"]),
      );
    });
  });

  describe("apply() - unsync_relationship", () => {
    it("removes the pair, keeping the source's others", () => {
      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
        },
      });

      Deltas.apply({
        unsync_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t1"}],
        },
      });

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t2"]),
      );
    });
  });

  describe("apply() - a frame carrying several ops", () => {
    it("applies each of them", () => {
      Deltas.apply({
        put_entity: {[TASK]: [{done: false, id: "t1", title: "Draft copy"}]},
      });

      Deltas.apply({
        put_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t3"}],
        },
        patch_entity: {[TASK]: [{id: "t1", title: "Ship it"}]},
        put_entity: {[PROJECT]: [{id: "p1", name: "Website"}]},
        unsync_entity: {[TASK]: ["t9"]},
      });

      assert.equal(LocalDatabase.getRow(TASK, "t1").title, "Ship it");
      assert.equal(LocalDatabase.getRow(PROJECT, "p1").name, "Website");

      assert.deepEqual(
        LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"),
        new Set(["t3"]),
      );
    });
  });

  // A row and an edge of its own can both be in one frame - a row that arrives with a pair added
  // in the same round is the ordinary case. They cannot disagree, because the server read both
  // from one round: the put states the whole target set, the edge states one pair of it, and the
  // set already reflects the pair. Applied either way round the facts land the same, which is
  // what lets the payload be grouped by op at all.
  describe("apply() - a row and an edge of its own in one frame", () => {
    const edge = {
      [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t2"}],
    };

    const rowHoldingBoth = {
      [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1", "t2"]}],
    };

    const rowHoldingOne = {
      [PROJECT]: [{id: "p1", name: "Website", tasks: ["t1"]}],
    };

    const targetIds = () =>
      new Set(LocalDatabase.getTargetIds(PROJECT, "tasks", "p1"));

    it("lands the same facts whichever way round an added pair is applied", () => {
      Deltas.apply({put_relationship: edge, put_entity: rowHoldingBoth});

      const edgeFirst = targetIds();

      LocalDatabase.reset();

      Deltas.apply({put_entity: rowHoldingBoth, put_relationship: edge});

      assert.deepEqual(edgeFirst, new Set(["t1", "t2"]));
      assert.deepEqual(targetIds(), edgeFirst);
    });

    it("lands the same facts whichever way round a removed pair is applied", () => {
      Deltas.apply({unsync_relationship: edge, put_entity: rowHoldingOne});

      const edgeFirst = targetIds();

      LocalDatabase.reset();

      Deltas.apply({put_entity: rowHoldingOne, unsync_relationship: edge});

      assert.deepEqual(edgeFirst, new Set(["t1"]));
      assert.deepEqual(targetIds(), edgeFirst);
    });
  });

  // The rows a frame WROTE, which is what a pending write of this client's is matched against to
  // learn its effect is in the base now. Written rather than merely mentioned: a delta the ingest
  // passes over changes nothing, so nothing about it is in there to be found.
  describe("apply() - the rows it wrote", () => {
    it("names a row it filed", () => {
      const written = Deltas.apply({
        put_entity: {[TASK]: [{id: "t1", title: "Draft copy"}]},
      });

      assert.deepStrictEqual(written, new Set([`${TASK} t1`]));
    });

    it("names a row it patched", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});

      const written = Deltas.apply({
        patch_entity: {[TASK]: [{id: "t1", title: "Ship it"}]},
      });

      assert.deepStrictEqual(written, new Set([`${TASK} t1`]));
    });

    it("names a row it unsynced", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});

      const written = Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});

      assert.deepStrictEqual(written, new Set([`${TASK} t1`]));
    });

    // A row this client created and its user may not read is dropped by a frame that can arrive
    // before the batch's answer, while only the pending create holds the row. Naming it lands the
    // create, so the answer files nothing.
    it("names a row it unsynced that it doesn't hold", () => {
      const written = Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});

      assert.deepStrictEqual(written, new Set([`${TASK} t1`]));
    });

    // An edge names the row whose relationships changed, which is the row a batch's own edge
    // write names - so the two match up.
    it("names an edge's source row rather than its target", () => {
      const written = Deltas.apply({
        put_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t1"}],
        },
      });

      assert.deepStrictEqual(written, new Set([`${PROJECT} p1`]));
    });

    it("names an edge's source row when the pair is removed", () => {
      const written = Deltas.apply({
        unsync_relationship: {
          [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t1"}],
        },
      });

      assert.deepStrictEqual(written, new Set([`${PROJECT} p1`]));
    });

    for (const op of ["put_relationship", "unsync_relationship"]) {
      it(`names nothing for a ${op} under a name the model doesn't have, and files nothing`, () => {
        Deltas.apply({put_entity: {[TASK]: [{id: "t1"}]}}, {logSeq: 5});

        const written = Deltas.apply(
          {
            [op]: {
              [TASK]: [{id: "t1", relationship: "holders", target_id: "p1"}],
            },
          },
          {logSeq: 8},
        );

        assert.deepStrictEqual(written, new Set());
        assert.isFalse(LocalDatabase.hasFacts(TASK, "holders", "t1"));
        assert.equal(LocalDatabase.logSeq(TASK, "t1"), 5);
      });
    }

    it("names every row of a frame carrying several", () => {
      const written = Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", name: "Board"}],
          [TASK]: [{id: "t1", title: "Draft copy"}],
        },
      });

      assert.deepStrictEqual(written, new Set([`${PROJECT} p1`, `${TASK} t1`]));
    });

    // The base is left exactly as it was, so a pending write on that row is NOT in it - and a
    // pending create told otherwise would go off the screen with nothing to put it back until the
    // answer arrived.
    it("names nothing for a patch it passed over", () => {
      const written = Deltas.apply({
        patch_entity: {[TASK]: [{id: "t9", title: "Ship it"}]},
      });

      assert.deepStrictEqual(written, new Set());
    });

    it("names nothing for a carried row it already held", () => {
      LocalDatabase.putRow(TASK, {id: "t1", title: "Draft copy"});

      const written = Deltas.apply(
        {put_entity: {[TASK]: [{id: "t1", title: "From the page"}]}},
        {insertOnly: true},
      );

      assert.deepStrictEqual(written, new Set());
    });

    it("names a carried row it filed", () => {
      const written = Deltas.apply(
        {put_entity: {[TASK]: [{id: "t1", title: "From the page"}]}},
        {insertOnly: true},
      );

      assert.deepStrictEqual(written, new Set([`${TASK} t1`]));
    });
  });

  describe("apply() - numbers above the final point", () => {
    const numbered = (created, updated, extra = {}) =>
      Object.assign(
        {
          id: "t1",
          server_created_seq: created,
          server_updated_seq: updated,
          title: "Draft copy",
        },
        extra,
      );

    it("holds a new row's numbers above the point back from the row", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(12, 12)]}});

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.isNull(row.server_created_seq);
      assert.isNull(row.server_updated_seq);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_created_seq: 12, server_updated_seq: 12},
        own: false,
      });
    });

    it("files numbers at or below the point as they came", () => {
      LocalDatabase.raiseFinal(12);

      Deltas.apply({put_entity: {[TASK]: [numbered(11, 12)]}});

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(row.server_created_seq, 11);
      assert.equal(row.server_updated_seq, 12);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("holds every number back while no point was told", () => {
      Deltas.apply({put_entity: {[TASK]: [numbered(1, 1)]}});

      assert.isNull(LocalDatabase.baseRow(TASK, "t1").server_created_seq);
      assert.isNotNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("keeps an updated row's previous number while a patch's waits", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(5, 8)]}});

      Deltas.apply({
        patch_entity: {
          [TASK]: [{id: "t1", server_updated_seq: 12, title: "Final copy"}],
        },
      });

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(row.title, "Final copy");
      assert.equal(row.server_created_seq, 5);
      assert.equal(row.server_updated_seq, 8);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 12},
        own: false,
      });
    });

    it("keeps a held row's previous number while a put's waits", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(5, 8)]}});
      Deltas.apply({put_entity: {[TASK]: [numbered(5, 15)]}});

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(row.server_created_seq, 5);
      assert.equal(row.server_updated_seq, 8);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 15},
        own: false,
      });
    });

    // A delivery sent again from an older place can bring a final number after a newer one that
    // waits.
    it("keeps a waiting number over an older one that is final", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(5, 12)]}});

      Deltas.apply({
        patch_entity: {[TASK]: [{id: "t1", server_updated_seq: 8}]},
      });

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 8);

      LocalDatabase.raiseFinal(12);

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 12);
    });

    it("keeps the own flag beside the row while its created number waits", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(12, 12, {$own: true})]}});

      assert.notProperty(LocalDatabase.baseRow(TASK, "t1"), "$own");
      assert.isTrue(LocalDatabase.waitingNumbers(TASK, "t1").own);
    });

    it("keeps the own flag through a later put that doesn't carry it", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(12, 12, {$own: true})]}});
      Deltas.apply({put_entity: {[TASK]: [numbered(12, 14)]}});

      assert.isTrue(LocalDatabase.waitingNumbers(TASK, "t1").own);
    });

    it("drops the own flag of a row whose created number is final", () => {
      LocalDatabase.raiseFinal(12);

      Deltas.apply({put_entity: {[TASK]: [numbered(11, 14, {$own: true})]}});

      assert.notProperty(LocalDatabase.baseRow(TASK, "t1"), "$own");

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {server_updated_seq: 14},
        own: false,
      });
    });

    it("keeps a carried row's numbers above the point beside it as shown", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply(
        {put_entity: {[TASK]: [numbered(12, 14)]}},
        {insertOnly: true},
      );

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.isNull(row.server_created_seq);
      assert.isNull(row.server_updated_seq);
      assert.deepEqual(LocalDatabase.carriedEntries(), [[TASK, "t1"]]);

      assert.deepStrictEqual(LocalDatabase.waitingNumbers(TASK, "t1"), {
        numbers: {},
        own: false,
        shown: {server_created_seq: 12, server_updated_seq: 14},
      });
    });

    it("files a carried row's numbers at or below the point as they came", () => {
      LocalDatabase.raiseFinal(12);

      Deltas.apply(
        {put_entity: {[TASK]: [numbered(11, 12)]}},
        {insertOnly: true},
      );

      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_created_seq, 11);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").server_updated_seq, 12);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    // The held row's values aren't the page's version, so the page's numbers aren't its own.
    it("takes no carried number for a row it holds, writing nothing", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(5, 8)]}});

      const written = Deltas.apply(
        {put_entity: {[TASK]: [numbered(5, 14, {title: "Final copy"})]}},
        {insertOnly: true},
      );

      assert.deepEqual(written, new Set());

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(row.title, "Draft copy");
      assert.equal(row.server_updated_seq, 8);
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("holds nothing for a patch naming a row it doesn't hold", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({
        patch_entity: {[TASK]: [{id: "t1", server_updated_seq: 12}]},
      });

      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });

    it("forgets a row's waiting numbers when the row goes", () => {
      LocalDatabase.raiseFinal(10);

      Deltas.apply({put_entity: {[TASK]: [numbered(12, 12)]}});
      Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});

      LocalDatabase.raiseFinal(20);

      assert.isNull(LocalDatabase.baseRow(TASK, "t1"));
      assert.isNull(LocalDatabase.waitingNumbers(TASK, "t1"));
    });
  });

  // A server of another build names an inverse in its own way, so the pairs of a to-many are all that
  // says what changed in it.
  describe("apply() - the inverse sets reversing a to-many", () => {
    const edge = (id, targetId) => ({
      [PROJECT]: [{id, relationship: "tasks", target_id: targetId}],
    });

    const owners = (id) =>
      Array.from(LocalDatabase.baseTargetIds(TASK, "owners", id));

    it("gain the source of an edge put", () => {
      Deltas.apply({put_entity: {[TASK]: [{id: "t1", owners: ["p1"]}]}});
      Deltas.apply({put_relationship: edge("p2", "t1")});

      assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);
    });

    it("lose the source of an edge dropped", () => {
      Deltas.apply({put_entity: {[TASK]: [{id: "t1", owners: ["p1", "p2"]}]}});
      Deltas.apply({unsync_relationship: edge("p2", "t1")});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    for (const op of ["put_entity", "patch_entity"]) {
      it(`follow the pairs a ${op} adds and leaves out`, () => {
        Deltas.apply({
          put_entity: {
            [PROJECT]: [{id: "p1", tasks: ["t1", "t2"]}],
            [TASK]: [
              {id: "t1", owners: ["p1"]},
              {id: "t2", owners: ["p1"]},
              {id: "t3", owners: ["p9"]},
            ],
          },
        });

        Deltas.apply({[op]: {[PROJECT]: [{id: "p1", tasks: ["t2", "t3"]}]}});

        assert.deepStrictEqual(owners("t1"), []);
        assert.deepStrictEqual(owners("t2"), ["p1"]);
        assert.deepStrictEqual(owners("t3"), ["p9", "p1"]);
      });
    }

    it("lose the source of an edge dropped when the target is of a lazy type", () => {
      globalThis.Hologram.sync.lazyTypes = [TASK];

      Deltas.apply({put_entity: {[TASK]: [{id: "t1", owners: ["p1"]}]}});
      Deltas.apply({unsync_relationship: edge("p1", "t1")});

      assert.deepStrictEqual(owners("t1"), []);
    });

    // The page's row left them alone, and the server tells no edge of a row it puts whole.
    it("gain the source of a row put whose pair a page filed first", () => {
      const deltas = {put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}};

      Deltas.apply({put_entity: {[TASK]: [{id: "t1", owners: []}]}});
      Deltas.apply(deltas, {insertOnly: true});
      Deltas.apply(deltas);

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    // A catch-up hands a row over without its pairs to rows of a lazy type.
    it("keep the source a row put leaves out when the target is of a lazy type", () => {
      globalThis.Hologram.sync.lazyTypes = [TASK];

      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", tasks: ["t1"]}],
          [TASK]: [
            {id: "t1", owners: ["p1"]},
            {id: "t2", owners: []},
          ],
        },
      });

      Deltas.apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t2"]}]}});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
      assert.deepStrictEqual(owners("t2"), ["p1"]);
    });

    for (const [title, deltas] of [
      ["an edge", {put_relationship: edge("p1", "t1")}],
      ["a row put", {put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}],
    ]) {
      it(`are started by ${title} of a lazy type`, () => {
        globalThis.Hologram.sync.lazyTypes = [PROJECT];
        LocalDatabase.putRow(TASK, {id: "t1"});

        Deltas.apply(deltas);

        assert.deepStrictEqual(owners("t1"), ["p1"]);
      });

      it(`aren't started by ${title} of a type that isn't lazy`, () => {
        LocalDatabase.putRow(TASK, {id: "t1"});

        Deltas.apply(deltas);

        assert.isFalse(LocalDatabase.hasFacts(TASK, "owners", "t1"));
      });

      it(`aren't started by ${title} whose target isn't held`, () => {
        globalThis.Hologram.sync.lazyTypes = [PROJECT];

        Deltas.apply(deltas);

        assert.isFalse(LocalDatabase.hasFacts(TASK, "owners", "t1"));
      });
    }

    // Projects are put ahead of the tasks they name.
    it("are started under a target put later in the frame", () => {
      globalThis.Hologram.sync.lazyTypes = [PROJECT];

      Deltas.apply({
        put_entity: {
          [PROJECT]: [{id: "p1", tasks: ["t1"]}],
          [TASK]: [{id: "t1"}],
        },
      });

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    it("are left alone by a page's row", () => {
      globalThis.Hologram.sync.lazyTypes = [PROJECT];
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.replaceFacts(TASK, "owners", "t2", ["p9"]);

      Deltas.apply(
        {put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1", "t2"]}]}},
        {insertOnly: true},
      );

      assert.isFalse(LocalDatabase.hasFacts(TASK, "owners", "t1"));
      assert.deepStrictEqual(owners("t2"), ["p9"]);
    });
  });

  // A server of another build puts a row without the sets of the inverses it names another way.
  describe("apply() - an inverse set a put row doesn't state", () => {
    const owners = (id) =>
      Array.from(LocalDatabase.baseTargetIds(TASK, "owners", id));

    const hasOwners = (id) => LocalDatabase.hasFacts(TASK, "owners", id);

    const put = (rows, opts) => Deltas.apply({put_entity: rows}, opts);

    it("is worked out from the pairs held, once the source type is synced", () => {
      LocalDatabase.markTypesSynced([PROJECT]);
      put({[PROJECT]: [{id: "p1", tasks: ["t1"]}, {id: "p2"}]});
      put({[TASK]: [{holders: ["p1"], id: "t1"}, {id: "t2"}]});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
      assert.deepStrictEqual(owners("t2"), []);
      assert.isTrue(hasOwners("t2"));
    });

    it("is worked out from the pairs the frame puts too", () => {
      LocalDatabase.markAllSynced();

      put({
        [TASK]: [{id: "t1"}],
        [PROJECT]: [{id: "p1", tasks: ["t1"]}],
      });

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    it("gains the pairs told later when it was worked out empty", () => {
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1"}]});
      put({[PROJECT]: [{id: "p1", tasks: ["t1"]}]});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    for (const [title, mark] of [
      ["the type's marker", () => LocalDatabase.markTypesSynced([PROJECT])],
      ["the whole pot's marker", () => LocalDatabase.markAllSynced()],
    ]) {
      it(`stays as it was until ${title}`, () => {
        LocalDatabase.replaceFacts(TASK, "owners", "t1", ["p9"]);

        put({[TASK]: [{id: "t1"}, {id: "t2"}]});
        put({[PROJECT]: [{id: "p1", tasks: ["t2"]}]});

        assert.deepStrictEqual(owners("t1"), ["p9"]);
        assert.isFalse(hasOwners("t2"));

        mark();

        assert.deepStrictEqual(owners("t1"), []);
        assert.deepStrictEqual(owners("t2"), ["p1"]);
      });
    }

    it("is left out of the row's record until the marker", () => {
      const facts = () => LocalDatabase.records([`${TASK} t1`])[0].facts;

      LocalDatabase.replaceFacts(TASK, "owners", "t1", ["p1"]);
      put({[PROJECT]: [{id: "p1", tasks: ["t1"]}]});
      put({[TASK]: [{id: "t1"}]});
      assert.notProperty(facts(), "owners");

      LocalDatabase.markAllSynced();
      assert.deepStrictEqual(facts().owners, ["p1"]);
    });

    it("stays as it was at the marker of another type", () => {
      put({[TASK]: [{id: "t1"}]});
      LocalDatabase.markTypesSynced([TASK]);

      assert.isFalse(hasOwners("t1"));
    });

    it("isn't worked out at the marker once a later put states it", () => {
      put({[TASK]: [{id: "t1"}]});
      put({[TASK]: [{id: "t1", owners: ["p1"]}]});
      LocalDatabase.markAllSynced();

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    it("isn't worked out at the marker for a row gone by then", () => {
      put({[TASK]: [{id: "t1"}]});
      Deltas.apply({unsync_entity: {[TASK]: ["t1"]}});
      LocalDatabase.markAllSynced();

      assert.isFalse(hasOwners("t1"));
    });

    for (const [title, forget] of [
      ["a refill", () => LocalDatabase.beginRefill()],
      ["a reset", () => LocalDatabase.reset()],
    ]) {
      it(`isn't worked out at the marker after ${title}`, () => {
        put({[TASK]: [{id: "t1"}]});
        forget();
        LocalDatabase.putRow(TASK, {id: "t1"});

        // The marker takes a carried row away, and its sets with it.
        LocalDatabase.unmarkCarried(TASK, "t1");
        LocalDatabase.markAllSynced();

        assert.isNotNull(LocalDatabase.baseRow(TASK, "t1"));
        assert.isFalse(hasOwners("t1"));
      });
    }

    // A page can file the set without the pair, so neither the old nor the new set of the source
    // names the row.
    it("loses a member no pair names", () => {
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1", owners: ["p1"]}]}, {insertOnly: true});

      put({[PROJECT]: [{id: "p1", tasks: []}]});
      assert.deepStrictEqual(owners("t1"), ["p1"]);

      put({[TASK]: [{id: "t1"}]});
      assert.deepStrictEqual(owners("t1"), []);
    });

    it("isn't touched when the put states it", () => {
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1", owners: ["p1"]}]});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    it("isn't touched by a patch", () => {
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1", owners: ["p1"]}]});
      Deltas.apply({patch_entity: {[TASK]: [{id: "t1", title: "a"}]}});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    it("isn't worked out for a page's row", () => {
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1"}]}, {insertOnly: true});

      assert.isFalse(hasOwners("t1"));
    });

    it("isn't worked out when the source type is lazy", () => {
      globalThis.Hologram.sync.lazyTypes = [PROJECT];
      LocalDatabase.markAllSynced();
      LocalDatabase.replaceFacts(TASK, "owners", "t1", ["p1"]);
      put({[TASK]: [{id: "t1"}]});

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    describe("with both types lazy", () => {
      beforeEach(() => {
        globalThis.Hologram.sync.lazyTypes = [PROJECT, TASK];
        LocalDatabase.markAllSynced();

        put({
          [PROJECT]: [
            {id: "p1", tasks: ["t1"]},
            {id: "p2", tasks: ["t1"]},
          ],
          [TASK]: [{id: "t1", owners: ["p1", "p2"]}],
        });
      });

      it("loses a member put with the row that no longer names it", () => {
        const before = LocalDatabase.changes();

        put(
          {[PROJECT]: [{id: "p1", tasks: []}], [TASK]: [{id: "t1"}]},
          {logSeq: 5},
        );

        assert.deepStrictEqual(owners("t1"), ["p2"]);
        assert.notEqual(LocalDatabase.changes(), before);
        assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
        assert.deepStrictEqual(LocalDatabase.takeMovedInverseKeys(), [
          `${TASK} t1`,
        ]);
      });

      it("keeps a member put with the row that still names it", () => {
        put({[TASK]: [{id: "t1"}], [PROJECT]: [{id: "p1", tasks: ["t1"]}]});

        assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);
      });

      it("keeps a member put with the row without its own set", () => {
        LocalDatabase.deleteRow(PROJECT, "p1");
        assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);

        put({[TASK]: [{id: "t1"}], [PROJECT]: [{id: "p1"}]});

        assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);
      });

      it("keeps a member whose row came in another frame", () => {
        put({[PROJECT]: [{id: "p1", tasks: []}]});
        put({[TASK]: [{id: "t1"}]});

        assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);
      });

      it("keeps a member put with the row that no longer names it when the row states the set", () => {
        put({
          [TASK]: [{id: "t1", owners: ["p1"]}],
          [PROJECT]: [{id: "p1", tasks: []}],
        });

        assert.deepStrictEqual(owners("t1"), ["p1"]);
      });

      it("isn't started by a member put with the row that doesn't name it", () => {
        put({[TASK]: [{id: "t2"}], [PROJECT]: [{id: "p1", tasks: ["t1"]}]});

        assert.isFalse(hasOwners("t2"));
      });
    });

    it("isn't worked out when the source type isn't served", () => {
      globalThis.Hologram.sync.syncedTypes = [TASK];
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1"}]});

      assert.isFalse(hasOwners("t1"));
    });

    it("walks no table when every set is stated", () => {
      LocalDatabase.markAllSynced();
      const reading = sinon.spy(LocalDatabase, "baseTable");

      try {
        put({[TASK]: [{id: "t1", owners: ["p1"]}]});
        sinon.assert.notCalled(reading);

        put({[TASK]: [{id: "t1"}, {id: "t2"}]});
        sinon.assert.calledOnceWithExactly(reading, PROJECT);
      } finally {
        reading.restore();
      }
    });

    it("leaves the frame's log seq with the row unless it changed", () => {
      LocalDatabase.markAllSynced();
      put({[PROJECT]: [{id: "p1", tasks: ["t1"]}]});
      put({[TASK]: [{id: "t1"}, {id: "t2"}]}, {logSeq: 5});

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
      assert.equal(LocalDatabase.logSeq(TASK, "t2"), 5);

      put({[TASK]: [{id: "t1"}]}, {logSeq: 8});

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
    });

    it("leaves no log seq with a row an answer changed", () => {
      LocalDatabase.markAllSynced();
      put({[TASK]: [{id: "t1"}]});
      LocalDatabase.markAnswered(TASK, "t1");
      put({[TASK]: [{id: "t1"}]}, {logSeq: 5});

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });
  });

  // An inverse isn't in the model digest, so a deploy can make it reverse another to-many while tabs
  // of the build before stay open.
  describe("apply() - an inverse set that reverses something else on the server", () => {
    const FOREIGN = {[TASK]: {owners: [PROJECT, "draft_tasks"]}};
    const SAME = {[TASK]: {owners: [PROJECT, "tasks"]}};

    const edge = (type, id, relationship, targetId) => ({
      [type]: [{id, relationship, target_id: targetId}],
    });

    const hasOwners = (id) => LocalDatabase.hasFacts(TASK, "owners", id);

    const owners = (id) =>
      Array.from(LocalDatabase.baseTargetIds(TASK, "owners", id));

    beforeEach(() => {
      globalThis.Hologram.sync.model[PROJECT].relationships.draft_tasks = {
        toMany: true,
        type: TASK,
      };

      Model.reset();
      LocalDatabase.markAllSynced();

      Deltas.apply({
        put_entity: {
          [PROJECT]: [
            {draft_tasks: [], id: "p1", tasks: ["t1"]},
            {draft_tasks: [], id: "p2", tasks: []},
          ],
          [TASK]: [{id: "t1", owners: ["p1"]}],
        },
      });
    });

    it("doesn't gain the source of an edge put", () => {
      const written = Deltas.apply(
        {
          put_relationship: {
            ...edge(PROJECT, "p2", "draft_tasks", "t1"),
            ...edge(TASK, "t1", "owners", "p2"),
          },
        },
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p1"]);
      assert.deepStrictEqual(written, new Set([`${PROJECT} p2`]));
    });

    it("doesn't lose the source of an edge dropped", () => {
      Deltas.apply(
        {
          unsync_relationship: {
            ...edge(PROJECT, "p1", "draft_tasks", "t1"),
            ...edge(TASK, "t1", "owners", "p1"),
          },
        },
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    it("is worked out from the pairs held for a row put", () => {
      Deltas.apply(
        {put_entity: {[TASK]: [{id: "t1", owners: ["p2"], title: "a"}]}},
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p1"]);

      const row = LocalDatabase.baseRow(TASK, "t1");

      assert.equal(row.title, "a");
      assert.notProperty(row, "owners");
    });

    it("stays as it was for a row patched", () => {
      const written = Deltas.apply(
        {patch_entity: {[TASK]: [{id: "t1", owners: ["p2"], title: "a"}]}},
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p1"]);
      assert.equal(LocalDatabase.baseRow(TASK, "t1").title, "a");
      assert.deepStrictEqual(written, new Set([`${TASK} t1`]));
    });

    it("follows the pairs of the to-many it reverses here", () => {
      Deltas.apply(
        {
          put_relationship: {
            ...edge(PROJECT, "p2", "tasks", "t1"),
            ...edge(TASK, "t1", "owners", "p3"),
          },
          unsync_relationship: edge(PROJECT, "p1", "tasks", "t1"),
        },
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p2"]);
    });

    it("waits for the marker of its source type for a row put before it", () => {
      LocalDatabase.beginRefill();

      Deltas.apply(
        {put_entity: {[TASK]: [{id: "t2", owners: ["p2"]}]}},
        {inverses: FOREIGN},
      );

      assert.isFalse(hasOwners("t2"));

      Deltas.apply({
        put_entity: {[PROJECT]: [{id: "p1", tasks: ["t2"]}, {id: "p2"}]},
      });

      LocalDatabase.markAllSynced();

      assert.deepStrictEqual(owners("t2"), ["p1"]);
    });

    it("is started by its own pairs when its source type is lazy", () => {
      globalThis.Hologram.sync.lazyTypes = [PROJECT];

      Deltas.apply(
        {put_entity: {[TASK]: [{id: "t2", owners: ["p2"]}]}},
        {inverses: FOREIGN},
      );

      assert.isFalse(hasOwners("t2"));

      Deltas.apply({put_relationship: edge(PROJECT, "p1", "tasks", "t2")});

      assert.deepStrictEqual(owners("t2"), ["p1"]);
    });

    it("loses only a member put with the row that no longer names it, with both types lazy", () => {
      globalThis.Hologram.sync.lazyTypes = [PROJECT, TASK];
      Deltas.apply({put_relationship: edge(PROJECT, "p2", "tasks", "t1")});
      assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);

      Deltas.apply(
        {
          put_entity: {
            [PROJECT]: [{draft_tasks: [], id: "p1", tasks: []}],
            [TASK]: [{id: "t1", owners: []}],
          },
        },
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p2"]);
    });

    it("keeps a member put with the row that still names it, with both types lazy", () => {
      globalThis.Hologram.sync.lazyTypes = [PROJECT, TASK];

      Deltas.apply(
        {
          put_entity: {
            [PROJECT]: [{draft_tasks: [], id: "p1", tasks: ["t1"]}],
            [TASK]: [{id: "t1", owners: []}],
          },
        },
        {inverses: FOREIGN},
      );

      assert.deepStrictEqual(owners("t1"), ["p1"]);
    });

    describe("for a page's row", () => {
      const putPage = (rowsByType) =>
        Deltas.apply(
          {put_entity: rowsByType},
          {insertOnly: true, inverses: FOREIGN},
        );

      it("is worked out from the pairs held", () => {
        Deltas.apply({put_relationship: edge(PROJECT, "p1", "tasks", "t2")});
        putPage({[TASK]: [{id: "t2", owners: ["p2"]}]});

        assert.deepStrictEqual(owners("t2"), ["p1"]);
      });

      it("is worked out from the pairs the page carries after it", () => {
        putPage({
          [TASK]: [{id: "t2", owners: []}],
          [PROJECT]: [{draft_tasks: [], id: "p3", tasks: ["t2"]}],
        });

        assert.deepStrictEqual(owners("t2"), ["p3"]);
      });

      it("isn't filed when its source type is lazy", () => {
        globalThis.Hologram.sync.lazyTypes = [PROJECT];
        Deltas.apply({put_relationship: edge(PROJECT, "p1", "tasks", "t2")});
        putPage({[TASK]: [{id: "t2", owners: ["p2"]}]});

        assert.isNotNull(LocalDatabase.baseRow(TASK, "t2"));
        assert.isFalse(hasOwners("t2"));
      });

      it("is left alone when the row is held", () => {
        LocalDatabase.replaceFacts(TASK, "owners", "t1", ["p2"]);
        putPage({[TASK]: [{id: "t1", owners: []}]});

        assert.deepStrictEqual(owners("t1"), ["p2"]);
      });

      it("isn't filed before its source type is synced", () => {
        LocalDatabase.reset();
        putPage({
          [TASK]: [{id: "t2", owners: ["p2"]}],
          [PROJECT]: [{draft_tasks: [], id: "p3", tasks: ["t2"]}],
        });

        assert.isNotNull(LocalDatabase.baseRow(TASK, "t2"));
        assert.isFalse(hasOwners("t2"));
      });
    });

    for (const [title, inverses] of [
      ["it reverses the same on the server", SAME],
      ["the server doesn't say what it reverses", undefined],
    ]) {
      it(`is taken as stated when ${title}`, () => {
        Deltas.apply(
          {put_relationship: edge(TASK, "t1", "owners", "p2")},
          {inverses},
        );

        assert.deepStrictEqual(owners("t1"), ["p1", "p2"]);

        Deltas.apply(
          {put_entity: {[TASK]: [{id: "t1", owners: ["p2"]}]}},
          {inverses},
        );

        assert.deepStrictEqual(owners("t1"), ["p2"]);
      });
    }

    it("leaves the given deltas as they were", () => {
      const deltas = {
        patch_entity: {[TASK]: [{id: "t1", owners: ["p2"]}]},
        put_entity: {[TASK]: [{id: "t2", owners: ["p2"]}]},
        put_relationship: edge(TASK, "t1", "owners", "p2"),
        unsync_relationship: edge(TASK, "t1", "owners", "p1"),
      };

      const before = structuredClone(deltas);

      Deltas.apply(deltas, {inverses: FOREIGN});

      assert.deepStrictEqual(deltas, before);
    });
  });

  describe("apply() - how far the log went when the rows were read", () => {
    const apply = (deltas, logSeq) => Deltas.apply(deltas, {logSeq});
    const logSeqs = (type, ...ids) =>
      ids.map((id) => LocalDatabase.logSeq(type, id));

    it("keeps the frame's seq with each row put", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}, {id: "t2"}]}}, 5);

      assert.deepStrictEqual(logSeqs(TASK, "t1", "t2"), [5, 5]);
    });

    it("keeps it with a row put whose sets are named", () => {
      apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}, 5);

      assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 5);
    });

    it("raises the one held for a row put again", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 5);
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 8);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
    });

    it("keeps the one held when it's higher than the frame's", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 8);
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 5);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
    });

    it("compares seqs past what a Number holds exactly, and keeps them as they came", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, "9007199254740993");
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, "9007199254740992");

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), "9007199254740993");
    });

    it("raises the one held for a row patched", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 5);
      apply({patch_entity: {[TASK]: [{id: "t1", title: "Moved"}]}}, 8);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
    });

    it("keeps the one held when it's higher than the frame's for a row patched", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 8);
      apply({patch_entity: {[TASK]: [{id: "t1", title: "Moved"}]}}, 5);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
    });

    // A fill's row states no set of a lazy type.
    it("keeps none with a row put over a set it doesn't state", () => {
      Deltas.apply(
        {put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}},
        {insertOnly: true},
      );

      apply({put_entity: {[PROJECT]: [{id: "p1"}]}}, 5);

      assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
    });

    it("raises the one held for a row put over a set it doesn't state", () => {
      apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}, 5);
      apply({put_entity: {[PROJECT]: [{id: "p1"}]}}, 8);

      assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 8);
    });

    it("keeps none with a row patched that held none", () => {
      Deltas.apply({put_entity: {[TASK]: [{id: "t1"}]}}, {insertOnly: true});
      apply({patch_entity: {[TASK]: [{id: "t1", title: "Moved"}]}}, 8);

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("keeps none with a row patched that isn't held", () => {
      apply({patch_entity: {[TASK]: [{id: "t1", title: "Moved"}]}}, 8);

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    for (const op of ["put_relationship", "unsync_relationship"]) {
      const edges = (...ids) => ({
        [op]: {
          [PROJECT]: ids.map((id) => ({
            id,
            relationship: "tasks",
            target_id: "t1",
          })),
        },
      });

      it(`raises the one held for a row with a ${op}`, () => {
        apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}, 5);
        apply(edges("p1"), 8);

        assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 8);
      });

      it(`keeps the one held when it's higher than the frame's for a row with a ${op}`, () => {
        apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}, 8);
        apply(edges("p1"), 5);

        assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 8);
      });

      it(`keeps none with a row with a ${op} that held none`, () => {
        LocalDatabase.putRow(PROJECT, {id: "p1"});
        LocalDatabase.addFact(PROJECT, "tasks", "p1", "t1");
        apply(edges("p1"), 8);

        assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
      });

      it(`keeps the frame's with a row put beside a ${op}`, () => {
        apply(
          {
            put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]},
            ...edges("p1"),
          },
          8,
        );

        assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 8);
      });
    }

    describe("with a row whose inverse set a pair told under its other end reads", () => {
      const forward = {
        [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t1"}],
      };

      const both = {
        ...forward,
        [TASK]: [{id: "t1", relationship: "owners", target_id: "p1"}],
      };

      for (const [op, before] of [
        ["put_relationship", []],
        ["unsync_relationship", ["p1"]],
      ]) {
        it(`forgets the one held when a ${op} changes the set`, () => {
          apply({put_entity: {[TASK]: [{id: "t1", owners: before}]}}, 5);
          apply({[op]: forward}, 8);

          assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
        });

        it(`raises the one held when the frame has its ${op} too`, () => {
          apply({put_entity: {[TASK]: [{id: "t1", owners: before}]}}, 5);
          apply({[op]: both}, 8);

          assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
        });
      }

      it("leaves the one held when the set has the pair already", () => {
        apply({put_entity: {[TASK]: [{id: "t1", owners: ["p1"]}]}}, 5);
        apply({put_relationship: forward}, 8);

        assert.equal(LocalDatabase.logSeq(TASK, "t1"), 5);
      });

      it("raises the one held when the frame patches the set too", () => {
        LocalDatabase.putRow(PROJECT, {id: "p1"});
        apply({put_entity: {[TASK]: [{id: "t1", owners: []}]}}, 5);

        apply(
          {
            patch_entity: {
              [PROJECT]: [{id: "p1", tasks: ["t1"]}],
              [TASK]: [{id: "t1", owners: ["p1"]}],
            },
          },
          8,
        );

        assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
      });
    });

    it("keeps none with a row dropped ahead of its edge", () => {
      apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}, 5);

      apply(
        {
          unsync_entity: {[PROJECT]: ["p1"]},
          unsync_relationship: {
            [PROJECT]: [{id: "p1", relationship: "tasks", target_id: "t1"}],
          },
        },
        8,
      );

      assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
    });

    it("leaves none with the rows of a frame that names none", () => {
      const rows = [{id: "t1"}, {id: "t2"}];

      apply({put_entity: {[TASK]: rows}}, 5);

      Deltas.apply({
        patch_entity: {[TASK]: [{id: "t2", title: "Moved"}]},
        put_entity: {[TASK]: [{id: "t1"}]},
      });

      assert.deepStrictEqual(logSeqs(TASK, "t1", "t2"), [null, null]);
    });

    it("keeps none with a row of a page that names none", () => {
      Deltas.apply({put_entity: {[TASK]: [{id: "t1"}]}}, {insertOnly: true});

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("keeps the page's with a row it carried, and raises it for a row patched", () => {
      Deltas.apply(
        {put_entity: {[TASK]: [{id: "t1"}]}},
        {insertOnly: true, logSeq: 5},
      );

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 5);

      apply({patch_entity: {[TASK]: [{id: "t1", title: "Moved"}]}}, 8);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 8);
    });

    // A frame can tell a pair of a row the client doesn't hold.
    it("keeps none with a page's row that has a set the page doesn't state", () => {
      LocalDatabase.addFact(PROJECT, "tasks", "p1", "t1");

      Deltas.apply(
        {put_entity: {[PROJECT]: [{id: "p1"}]}},
        {insertOnly: true, logSeq: 5},
      );

      assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
    });

    it("leaves the one of a held row a page carries again", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 5);

      Deltas.apply(
        {put_entity: {[TASK]: [{id: "t1"}]}},
        {insertOnly: true, logSeq: 8},
      );

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 5);
    });

    it("forgets the one of a row dropped", () => {
      apply({put_entity: {[TASK]: [{id: "t1"}]}}, 5);
      apply({unsync_entity: {[TASK]: ["t1"]}}, 8);

      assert.isNull(LocalDatabase.logSeq(TASK, "t1"));
    });

    it("forgets the one of a row whose set names a dropped row, and no other", () => {
      apply(
        {
          put_entity: {
            [PROJECT]: [
              {id: "p1", tasks: ["t1"]},
              {id: "p2", tasks: ["t2"]},
            ],
          },
        },
        5,
      );

      apply({unsync_entity: {[TASK]: ["t1"]}}, 8);

      assert.deepStrictEqual(logSeqs(PROJECT, "p1", "p2"), [null, 5]);
    });

    it("keeps none with a row put whose set names a row the frame drops", () => {
      apply(
        {
          put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]},
          unsync_entity: {[TASK]: ["t1"]},
        },
        8,
      );

      assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
    });

    it("forgets the one of a row whose set names a row dropped by hash", () => {
      apply(
        {
          put_entity: {
            [PROJECT]: [{id: "p1", tasks: ["t1"]}],
            [TASK]: [{id: "t1"}],
          },
        },
        5,
      );

      apply(
        {
          unsync_hashed: {
            [TASK]: [
              {digests: [DropDigest.digest("salt", "t1")], salt: "salt"},
            ],
          },
        },
        8,
      );

      assert.isNull(LocalDatabase.logSeq(PROJECT, "p1"));
    });

    it("keeps the higher one held before the frame with a row put after a drop out of its set", () => {
      apply({put_entity: {[PROJECT]: [{id: "p1", tasks: ["t1"]}]}}, 9);

      apply(
        {
          keep_hashed: {[TASK]: [{digests: [], salt: "salt"}]},
          put_entity: {[PROJECT]: [{id: "p1", tasks: []}]},
        },
        8,
      );

      assert.equal(LocalDatabase.logSeq(PROJECT, "p1"), 9);
    });
  });

  describe("apply() - an op this build does not know", () => {
    it("raises rather than passing it over", () => {
      assert.throw(
        () => Deltas.apply({rename_entity: {[TASK]: [{id: "t1"}]}}),
        HologramRuntimeError,
        "unknown sync delta op: rename_entity",
      );
    });
  });
});
