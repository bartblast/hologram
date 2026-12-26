"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Clock from "../../assets/js/clock.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Overlay", () => {
  let originalSync;

  const JOB = "MyApp.Jobs.Notify";
  const TODO = "MyApp.Todo";

  // The instant every stamp below is taken at, so an expected timestamp is a value rather than
  // whatever the machine's clock read.
  const nowMs = 1_756_100_000_123;
  const stamp = nowMs * 1000;
  const timestamp = "2025-08-25T05:33:20.123000Z";

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        [TODO]: {
          attributes: {
            created_at: "datetime",
            done: "boolean",
            id: "id",
            title: "string",
            updated_at: "datetime",
            votes: "integer",
          },
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {
            project: {optional: true, toMany: false, type: "MyApp.Project"},
          },
          serverOnly: [],
        },
      },
    };

    Clock.reset();
    Model.reset();
    Overlay.reset();
  });

  // Mocha runs every suite in one process and the overlay is module state, so a batch left pushed
  // here would fold itself into another file's reads.
  afterEach(() => {
    Overlay.reset();

    globalThis.Hologram.sync = originalSync;
  });

  const base = (overrides = {}) =>
    Object.assign(
      {
        created_at: "2026-01-01T00:00:00.000000Z",
        done: false,
        id: "t1",
        project_id: "p1",
        server_created_at: "2026-01-01T00:00:01.000000Z",
        server_updated_at: "2026-01-01T00:00:02.000000Z",
        title: "Draft copy",
        title$sort: "draft copy",
        updated_at: "2026-01-01T00:00:00.000000Z",
        votes: 3,
        $revisions: {done: 10, project_id: 10, title: 10, votes: 10},
      },
      overrides,
    );

  const cancelWrite = (overrides = {}) =>
    Object.assign({entity_id: "j1", entity_type: JOB, op: "cancel"}, overrides);

  const createWrite = (overrides = {}) =>
    Object.assign(
      {
        entity_id: "t1",
        entity_type: TODO,
        new_data: {done: false, project_id: "p1", title: "Łódź", votes: 0},
        op: "create",
        stamp,
      },
      overrides,
    );

  const declareJob = () => {
    globalThis.Hologram.sync.model[JOB] = {
      attributes: {
        actor_kind: "enum",
        attempt: "integer",
        created_at: "datetime",
        ended_at: "datetime",
        error: "string",
        id: "id",
        label: "string",
        node: "string",
        scheduled_at: "datetime",
        started_at: "datetime",
        status: "enum",
        updated_at: "datetime",
      },
      constraints: {},
      defaults: {
        actor_kind: Type.atom("visitor"),
        attempt: Type.integer(0),
        status: Type.atom("queued"),
      },
      enumValues: {
        actor_kind: ["user", "visitor", "server"],
        status: ["queued", "running", "done", "failed", "cancelled"],
      },
      frameworkFields: [
        "actor",
        "actor_id",
        "actor_kind",
        "attempt",
        "ended_at",
        "error",
        "node",
        "scheduled_at",
        "started_at",
        "status",
      ],
      relationships: {
        actor: {optional: true, toMany: false, type: "MyApp.User"},
      },
      serverOnly: ["error", "node"],
    };

    Model.reset();
  };

  const jobRow = (overrides = {}) =>
    Object.assign(
      {
        attempt: 1,
        ended_at: null,
        error$sort: null,
        id: "j1",
        label: "a",
        label$sort: "a",
        node$sort: null,
        status: "running",
        updated_at: "2026-01-01T00:00:00.000000Z",
        $revisions: {attempt: 10, ended_at: 10, label: 10, status: 10},
      },
      overrides,
    );

  const updateWrite = (overrides = {}) =>
    Object.assign(
      {entity_id: "t1", entity_type: TODO, op: "update", stamp},
      overrides,
    );

  const pushed = (...writes) => {
    const batch = new Batch("todos");

    for (const write of writes) {
      batch.append(write);
    }

    Overlay.push(batch);

    return batch;
  };

  describe("batchesOf()", () => {
    it("answers the batches writing any of the types, in the order they were made", () => {
      const first = pushed(createWrite());
      pushed({...createWrite(), entity_type: "MyApp.Note"});
      const third = pushed({
        ...createWrite({entity_id: "p1"}),
        entity_type: "MyApp.Project",
      });

      const batches = Overlay.batchesOf([TODO, "MyApp.Project"]);

      assert.lengthOf(batches, 2);
      assert.strictEqual(batches[0], first);
      assert.strictEqual(batches[1], third);
    });

    it("answers a batch whose write's frame has come back", () => {
      const batch = pushed(createWrite());
      batch.syncedWriteIndexes.add(0);

      const batches = Overlay.batchesOf([TODO]);

      assert.lengthOf(batches, 1);
      assert.strictEqual(batches[0], batch);
    });
  });

  describe("foldedOf()", () => {
    // As DataLayer compares what it noted.
    const isSame = (after, before) =>
      after.length === before.length &&
      after.every((value, index) => value === before[index]);

    it("stays equal while the same writes fold, whatever other types' batches do", () => {
      pushed(createWrite());
      const before = Overlay.foldedOf([TODO]);

      pushed({...createWrite(), entity_type: "MyApp.Note"});

      const after = Overlay.foldedOf([TODO]);

      assert.isTrue(isSame(after, before));
    });

    for (const [what, change] of [
      ["a batch is pushed", () => pushed(createWrite({entity_id: "t3"}))],
      ["a batch is removed", (batch) => Overlay.remove(batch)],
      ["a batch is numbered", (batch) => batch.seal(4)],
      [
        "a write is added",
        (batch) => batch.append(updateWrite({new_data: {}})),
      ],
      [
        "a write takes the place of another",
        (batch) => {
          batch.writes.pop();
          batch.append(createWrite({entity_id: "t3"}));
        },
      ],
      ["a write lands", (batch) => batch.syncedWriteIndexes.add(0)],
      [
        "a page's row includes a write",
        (batch) => batch.includedWriteIndexes.add(0),
      ],
    ]) {
      it(`differs once ${what}`, () => {
        const batch = pushed(createWrite());
        const before = Overlay.foldedOf([TODO]);

        change(batch);

        const after = Overlay.foldedOf([TODO]);

        assert.isFalse(isSame(after, before));
      });
    }
  });

  describe("holds()", () => {
    it("holds a pushed batch until it is removed", () => {
      const batch = pushed(createWrite());
      assert.isTrue(Overlay.holds(batch));

      Overlay.remove(batch);
      assert.isFalse(Overlay.holds(batch));
    });
  });

  describe("without()", () => {
    it("runs the function over the rows as they stand without the given batches", () => {
      const left = pushed(updateWrite({new_data: {title: "Left"}}));
      const votes = pushed(updateWrite({new_data: {votes: 9}}));

      const row = Overlay.without([left], () =>
        Overlay.foldRow(TODO, "t1", base()),
      );

      assert.equal(row.title, "Draft copy");
      assert.equal(row.votes, 9);

      const after = Overlay.foldRow(TODO, "t1", base());

      assert.equal(after.title, "Left");
      assert.equal(after.votes, 9);

      const batches = Overlay.batchesOf([TODO]);

      assert.equal(batches.length, 2);
      assert.strictEqual(batches[0], left);
      assert.strictEqual(batches[1], votes);
    });

    it("puts the batches back once the function raises", () => {
      const batch = pushed(createWrite());
      const other = pushed(createWrite());

      assert.throws(
        () =>
          Overlay.without([batch], () => {
            assert.isFalse(Overlay.holds(batch));

            throw new Error("my_error");
          }),
        "my_error",
      );

      const batches = Overlay.batchesOf([TODO]);

      assert.equal(batches.length, 2);
      assert.strictEqual(batches[0], batch);
      assert.strictEqual(batches[1], other);
    });
  });

  describe("durability()", () => {
    it("reads a row no pending write names as confirmed", () => {
      assert.equal(Overlay.durability(TODO, "t1"), "confirmed");
    });

    it("reads a row a pending write names as applied", () => {
      pushed(createWrite());

      assert.equal(Overlay.durability(TODO, "t1"), "applied");
    });
  });

  describe("foldRow()", () => {
    it("answers the base itself when no pending write names the row", () => {
      const row = base();

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });

    it("builds the row a create will store", () => {
      pushed(createWrite());

      assert.deepStrictEqual(Overlay.foldRow(TODO, "t1", null), {
        created_at: timestamp,
        done: false,
        id: "t1",
        project_id: "p1",
        server_created_at: null,
        server_created_seq: null,
        server_updated_at: null,
        server_updated_seq: null,
        title: "Łódź",
        title$sort: "lodz",
        updated_at: timestamp,
        votes: 0,
        $revisions: {
          done: stamp,
          project_id: stamp,
          title: stamp,
          votes: stamp,
        },
      });
    });

    describe("of a created job", () => {
      beforeEach(() => {
        declareJob();
        pushed(createWrite({entity_id: "j1", entity_type: JOB, new_data: {}}));
      });

      afterEach(() => {
        LocalDatabase.actorEntityId = null;
      });

      it("gives it the defaults of the framework's attributes", () => {
        const row = Overlay.foldRow(JOB, "j1", null);

        assert.strictEqual(row.attempt, 0);
        assert.strictEqual(row.status, "queued");
        assert.notProperty(row, "ended_at");
        assert.notProperty(row, "scheduled_at");
        assert.notProperty(row, "started_at");
        assert.notProperty(row.$revisions, "attempt");
      });

      it("stamps it with the signed-in user", () => {
        LocalDatabase.actorEntityId = "u1";

        const row = Overlay.foldRow(JOB, "j1", null);

        assert.strictEqual(row.actor_id, "u1");
        assert.strictEqual(row.actor_kind, "user");
        assert.notProperty(row.$revisions, "actor_id");
        assert.notProperty(row.$revisions, "actor_kind");
      });

      it("stamps a visitor's with no actor", () => {
        const row = Overlay.foldRow(JOB, "j1", null);

        assert.isNull(row.actor_id);
        assert.strictEqual(row.actor_kind, "visitor");
      });

      it("stamps it as a visitor's when the app has no user entity type", () => {
        globalThis.Hologram.sync.model[JOB].relationships = {};
        Model.reset();

        LocalDatabase.actorEntityId = "u1";

        const row = Overlay.foldRow(JOB, "j1", null);

        assert.isNull(row.actor_id);
        assert.strictEqual(row.actor_kind, "visitor");
      });

      it("stamps it in the table a query reads", () => {
        LocalDatabase.actorEntityId = "u1";

        const row = Overlay.foldTable(JOB, {}).j1;

        assert.strictEqual(row.actor_id, "u1");
        assert.strictEqual(row.actor_kind, "user");
      });

      it("answers the base row as the server stamped it", () => {
        LocalDatabase.actorEntityId = "u1";

        const row = {actor_id: null, actor_kind: "server", id: "j1"};

        assert.strictEqual(Overlay.foldRow(JOB, "j1", row), row);
      });
    });

    it("timestamps a create from the moment its writer made it", () => {
      const daysAgo = (nowMs - 2 * 86_400_000) * 1000;

      pushed(createWrite({stamp: daysAgo}));

      const row = Overlay.foldRow(TODO, "t1", null);

      assert.equal(row.created_at, "2025-08-23T05:33:20.123000Z");
      assert.equal(row.created_at, row.updated_at);
    });

    it("timestamps a write to the last digit of its stamp", () => {
      pushed(createWrite());

      pushed(updateWrite({new_data: {title: "Ship it"}, stamp: stamp + 1}));

      const row = Overlay.foldRow(TODO, "t1", null);

      assert.equal(row.created_at, timestamp);
      assert.equal(row.updated_at, "2025-08-25T05:33:20.123001Z");
    });

    // The server's pair is when the row reaches the server, which a pending update has not - so
    // the row keeps the times the server last gave it until its own row says otherwise.
    it("leaves the server's pair of the base under a pending update", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.server_created_at, "2026-01-01T00:00:01.000000Z");
      assert.equal(row.server_updated_at, "2026-01-01T00:00:02.000000Z");
    });

    // Nothing but this client writes an id this client minted, so a base row under one can only be
    // the frame confirming this create. The server's copy is the better one - it carries whatever
    // the server settled beyond what the write named - so it is what stands.
    it("answers the base row the confirming frame delivered first", () => {
      pushed(createWrite());

      const row = base({title: "From the frame"});

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });

    it("writes the values an update names over the base", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.title, "Ship it");
      assert.equal(row.title$sort, "ship it");
      assert.isFalse(row.done);
    });

    it("takes the revision of every field an update names, and leaves the rest", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      assert.deepStrictEqual(Overlay.foldRow(TODO, "t1", base()).$revisions, {
        done: 10,
        project_id: 10,
        title: stamp,
        votes: 10,
      });
    });

    it("leaves a column the base has moved past the write's stamp", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = Overlay.foldRow(
        TODO,
        "t1",
        base({
          $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
        }),
      );

      assert.equal(row.title, "Draft copy");
      assert.equal(row.$revisions.title, stamp + 1);
    });

    it("applies the columns that still win and leaves the ones that lost, within one write", () => {
      pushed(updateWrite({new_data: {done: true, title: "Ship it"}}));

      const row = Overlay.foldRow(
        TODO,
        "t1",
        base({
          $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
        }),
      );

      assert.isTrue(row.done);
      assert.equal(row.$revisions.done, stamp);
      assert.equal(row.title, "Draft copy");
      assert.equal(row.$revisions.title, stamp + 1);
    });

    // The server stores a client's stamp verbatim for a value it accepts, so a revision equal to
    // the write's own stamp says the write is already in the base - and applying it again is
    // work with no effect, which is why the base comes back as it stands.
    it("reads its own landed value as the base", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = base({
        title: "Ship it",
        title$sort: "ship it",
        $revisions: {done: 10, project_id: 10, title: stamp, votes: 10},
      });

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });

    it("leaves updated_at alone when every column of the write has lost", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = Overlay.foldRow(
        TODO,
        "t1",
        base({
          $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
        }),
      );

      assert.equal(row.updated_at, "2026-01-01T00:00:00.000000Z");
    });

    it("moves a counter by the amount and leaves its revision alone", () => {
      pushed(updateWrite({attribute_ops: {votes: {increment: 2}}}));

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.votes, 5);
      assert.equal(row.$revisions.votes, 10);
    });

    it("moves a counter across what a Number holds exactly", () => {
      pushed(updateWrite({attribute_ops: {votes: {increment: 2}}}));

      const row = Overlay.foldRow(TODO, "t1", base({votes: 9007199254740991}));

      assert.strictEqual(row.votes, 9007199254740993n);
    });

    it("moves a big counter back to a Number once a Number holds it", () => {
      pushed(updateWrite({attribute_ops: {votes: {increment: -2}}}));

      const row = Overlay.foldRow(TODO, "t1", base({votes: 9007199254740993n}));

      assert.strictEqual(row.votes, 9007199254740991);
    });

    // A move is not a claim about the value, so there is nothing for it to lose and no revision to
    // judge it by. What keeps a move that has already landed from counting twice is the batch's
    // syncedWriteIndexes - the server advances a contended counter's revision by one rather than to
    // the mover's stamp, so the revision cannot answer that question at all.
    it("moves a counter whatever revision the base holds for it", () => {
      pushed(updateWrite({attribute_ops: {votes: {increment: 2}}}));

      const row = Overlay.foldRow(
        TODO,
        "t1",
        base({
          votes: 5,
          $revisions: {done: 10, project_id: 10, title: 10, votes: stamp + 1},
        }),
      );

      assert.equal(row.votes, 7);
    });

    // The frame carrying this write has already been applied, so the base holds its effect as the
    // server resolved it - folding it on top again would add the same move a second time.
    it("passes over a write whose frame has already arrived", () => {
      const batch = pushed(
        updateWrite({attribute_ops: {votes: {increment: 2}}}),
      );
      batch.land(new Set([`${TODO} t1`]));

      const row = base({votes: 5});

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });

    // A batch's writes can reach two windows and come back as two frames, so one of its rows can
    // be in the base while the other is still only this client's.
    it("applies a write on a row no frame has carried, beside one that has", () => {
      const batch = pushed(
        updateWrite({new_data: {title: "Landed"}}),
        updateWrite({entity_id: "t2", new_data: {title: "Still mine"}}),
      );

      batch.land(new Set([`${TODO} t1`]));

      const landedRow = base();
      const pendingRow = base({id: "t2"});

      assert.strictEqual(Overlay.foldRow(TODO, "t1", landedRow), landedRow);
      assert.equal(Overlay.foldRow(TODO, "t2", pendingRow).title, "Still mine");
    });

    it("stamps an update's updated_at from the write", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = base({updated_at: "2025-01-01T00:00:00.000000Z"});

      assert.equal(Overlay.foldRow(TODO, "t1", row).updated_at, timestamp);
    });

    it("stamps updated_at from the write on a row holding none", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = base();
      delete row.updated_at;

      assert.equal(Overlay.foldRow(TODO, "t1", row).updated_at, timestamp);
    });

    it("keeps a later updated_at under a pending value change", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.title, "Ship it");
      assert.equal(row.updated_at, "2026-01-01T00:00:00.000000Z");
    });

    it("keeps a later updated_at under a pending increment", () => {
      pushed(updateWrite({attribute_ops: {votes: {increment: 2}}}));

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.votes, 5);
      assert.equal(row.updated_at, "2026-01-01T00:00:00.000000Z");
    });

    it("leaves the base object untouched", () => {
      const row = base();

      pushed(updateWrite({new_data: {title: "Ship it"}}));
      Overlay.foldRow(TODO, "t1", row);

      assert.equal(row.title, "Draft copy");
      assert.equal(row.$revisions.title, 10);
    });

    it("answers nothing for an update onto a row that is gone", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      assert.isNull(Overlay.foldRow(TODO, "t1", null));
    });

    it("answers nothing for a delete of a row nothing moved past the stamp", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      assert.isNull(Overlay.foldRow(TODO, "t1", base()));
    });

    // One column is enough: a delete is a claim about every column at once, so a newer edit to any
    // of them is a newer edit than the delete, and the server will keep the row.
    it("keeps a row a newer edit moved past the delete's stamp", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      const row = base({
        $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
      });

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });

    it("answers nothing for a delete of a row holding no revisions", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      assert.isNull(Overlay.foldRow(TODO, "t1", base({$revisions: {}})));
    });

    describe("of a cancelled job", () => {
      beforeEach(() => {
        declareJob();
      });

      for (const status of ["queued", "running"]) {
        it(`shows a ${status} one as cancelled and changes nothing else`, () => {
          pushed(cancelWrite());

          const row = jobRow({status});

          assert.deepStrictEqual(
            Overlay.foldRow(JOB, "j1", row),
            jobRow({status: "cancelled"}),
          );

          assert.deepStrictEqual(row, jobRow({status}));
        });
      }

      for (const status of ["done", "failed", "cancelled"]) {
        it(`answers the base itself for a ${status} one`, () => {
          pushed(cancelWrite());

          const row = jobRow({status});

          assert.strictEqual(Overlay.foldRow(JOB, "j1", row), row);
        });
      }

      it("answers nothing for a row that is gone", () => {
        pushed(cancelWrite());

        assert.isNull(Overlay.foldRow(JOB, "j1", null));
      });

      it("shows a job created in the same batch as cancelled", () => {
        pushed(
          createWrite({entity_id: "j1", entity_type: JOB, new_data: {}}),
          cancelWrite(),
        );

        const row = Overlay.foldRow(JOB, "j1", null);

        assert.strictEqual(row.status, "cancelled");
        assert.strictEqual(row.updated_at, timestamp);
        assert.notProperty(row, "ended_at");
        assert.notProperty(row.$revisions, "status");
      });

      it("shows a job created in an earlier batch as cancelled", () => {
        pushed(createWrite({entity_id: "j1", entity_type: JOB, new_data: {}}));
        pushed(cancelWrite());

        assert.strictEqual(
          Overlay.foldRow(JOB, "j1", null).status,
          "cancelled",
        );
      });

      it("passes over a cancel whose frame has already arrived", () => {
        const batch = pushed(cancelWrite());
        batch.land(new Set([`${JOB} j1`]));

        const row = jobRow();

        assert.strictEqual(Overlay.foldRow(JOB, "j1", row), row);
      });
    });

    describe("of a deleted job", () => {
      const job = (revisions) => ({
        attempt: 1,
        id: "j1",
        label: "a",
        status: "done",
        $revisions: {
          actor_id: 10,
          actor_kind: 10,
          attempt: 10,
          label: 10,
          ended_at: 10,
          scheduled_at: 10,
          started_at: 10,
          status: 10,
          ...revisions,
        },
      });

      beforeEach(() => {
        declareJob();
        pushed({entity_id: "j1", entity_type: JOB, op: "delete", stamp});
      });

      it("answers nothing when the framework's fields moved past the stamp", () => {
        const row = job({
          actor_id: stamp + 1,
          actor_kind: stamp + 1,
          attempt: stamp + 1,
          ended_at: stamp + 1,
          scheduled_at: stamp + 1,
          started_at: stamp + 1,
          status: stamp + 1,
        });

        assert.isNull(Overlay.foldRow(JOB, "j1", row));
      });

      it("keeps the row when an app's field moved past the stamp", () => {
        const row = job({label: stamp + 1});

        assert.strictEqual(Overlay.foldRow(JOB, "j1", row), row);
      });
    });

    it("keeps a row whose own field, named like a job's framework field, moved past the delete's stamp", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      const row = base({$revisions: {status: stamp + 1, title: 10}});

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });

    it("leaves the row as it was for an edge, which changes no column", () => {
      pushed({
        entity_id: "t1",
        entity_type: TODO,
        op: "add_relationship",
        relationship: "tags",
        stamp,
        target_id: "g1",
      });

      assert.deepStrictEqual(Overlay.foldRow(TODO, "t1", base()), base());
    });

    it("stacks the batches in the order they were made", () => {
      pushed(updateWrite({new_data: {title: "Second"}}));
      pushed(updateWrite({new_data: {title: "Third"}, stamp: stamp + 1}));

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.title, "Third");
      assert.equal(row.$revisions.title, stamp + 1);
    });

    it("stacks the writes of one batch in the order they were made", () => {
      pushed(
        updateWrite({new_data: {title: "Second"}}),
        updateWrite({new_data: {title: "Third"}, stamp: stamp + 1}),
      );

      assert.equal(Overlay.foldRow(TODO, "t1", base()).title, "Third");
    });

    // The guard test below never reaches the write walk - it returns at names() - so this is the
    // one that pins that the walk itself filters by id.
    it("applies only the writes naming the row, when its batch names others too", () => {
      pushed(
        updateWrite({new_data: {title: "Mine"}}),
        createWrite({entity_id: "t2", new_data: {title: "Not mine", votes: 0}}),
      );

      const row = Overlay.foldRow(TODO, "t1", base());

      assert.equal(row.id, "t1");
      assert.equal(row.title, "Mine");
    });

    it("passes over a pending write naming another row of the same type", () => {
      pushed(updateWrite({entity_id: "t2", new_data: {title: "Ship it"}}));

      const row = base();

      assert.strictEqual(Overlay.foldRow(TODO, "t1", row), row);
    });
  });

  describe("foldTable()", () => {
    const table = (...rows) =>
      Object.fromEntries(rows.map((row) => [row.id, row]));

    it("answers the base itself when no pending write names the type", () => {
      const held = table(base());

      assert.strictEqual(Overlay.foldTable(TODO, held), held);
    });

    it("answers the base itself when the pending writes name another type", () => {
      pushed(createWrite({entity_type: "MyApp.Other"}));

      const held = table(base());

      assert.strictEqual(Overlay.foldTable(TODO, held), held);
    });

    it("puts a created row in the table", () => {
      pushed(createWrite({entity_id: "t2"}));

      const folded = Overlay.foldTable(TODO, table(base()));

      assert.deepStrictEqual(Object.keys(folded).sort(), ["t1", "t2"]);
      assert.equal(folded.t2.title, "Łódź");
    });

    it("takes a deleted row out of the table", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      assert.deepStrictEqual(Overlay.foldTable(TODO, table(base())), {});
    });

    it("keeps a deleted row a newer edit moved past", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      const row = base({
        $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
      });

      assert.deepStrictEqual(Object.keys(Overlay.foldTable(TODO, table(row))), [
        "t1",
      ]);
    });

    it("passes over a delete of a row the table does not hold", () => {
      pushed({entity_id: "t9", entity_type: TODO, op: "delete", stamp});

      assert.deepStrictEqual(
        Object.keys(Overlay.foldTable(TODO, table(base()))),
        ["t1"],
      );
    });

    it("shows an updated row as its writer left it", () => {
      pushed(updateWrite({new_data: {title: "Ship it"}}));

      assert.equal(Overlay.foldTable(TODO, table(base())).t1.title, "Ship it");
    });

    it("shows only the jobs that haven't ended as cancelled", () => {
      declareJob();
      pushed(cancelWrite(), cancelWrite({entity_id: "j2"}));

      const held = table(
        jobRow(),
        jobRow({id: "j2", status: "done"}),
        jobRow({id: "j3"}),
      );

      const folded = Overlay.foldTable(JOB, held);

      assert.strictEqual(folded.j1.status, "cancelled");
      assert.strictEqual(folded.j2, held.j2);
      assert.strictEqual(folded.j3, held.j3);
      assert.strictEqual(held.j1.status, "running");
    });

    it("passes over a write whose frame has already arrived", () => {
      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));
      batch.land(new Set([`${TODO} t1`]));

      const held = base();

      assert.strictEqual(Overlay.foldTable(TODO, table(held))[held.id], held);
    });

    it("leaves the base table and its rows untouched", () => {
      const row = base();
      const held = table(row);

      pushed(updateWrite({new_data: {title: "Ship it"}}));
      pushed(createWrite({entity_id: "t2"}));
      Overlay.foldTable(TODO, held);

      assert.deepStrictEqual(Object.keys(held), ["t1"]);
      assert.equal(row.title, "Draft copy");
    });

    it("reads a write appended after an earlier fold, so an action reads its own writes", () => {
      const held = table(base());
      const batch = pushed(updateWrite({new_data: {title: "First"}}));

      assert.equal(Overlay.foldTable(TODO, held).t1.title, "First");

      batch.append(
        updateWrite({new_data: {title: "Second"}, stamp: stamp + 1}),
      );

      assert.equal(Overlay.foldTable(TODO, held).t1.title, "Second");
    });
  });

  describe("foldTargetIds()", () => {
    const addEdge = (overrides = {}) =>
      Object.assign(
        {
          entity_id: "t1",
          entity_type: TODO,
          op: "add_relationship",
          relationship: "tags",
          stamp,
          target_id: "g2",
        },
        overrides,
      );

    it("answers the base itself when no pending write names the row", () => {
      const held = new Set(["g1"]);

      assert.strictEqual(Overlay.foldTargetIds(TODO, "tags", "t1", held), held);
    });

    it("adds the target an edge names", () => {
      pushed(addEdge());

      assert.deepStrictEqual(
        Overlay.foldTargetIds(TODO, "tags", "t1", new Set(["g1"])),
        new Set(["g1", "g2"]),
      );
    });

    it("removes the target a deleted edge names", () => {
      pushed(addEdge({op: "delete_relationship", target_id: "g1"}));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(TODO, "tags", "t1", new Set(["g1", "g2"])),
        new Set(["g2"]),
      );
    });

    it("passes over an edge of another relationship", () => {
      pushed(addEdge({relationship: "labels"}));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(TODO, "tags", "t1", new Set(["g1"])),
        new Set(["g1"]),
      );
    });

    it("empties the set when the source row is deleted", () => {
      pushed({entity_id: "t1", entity_type: TODO, op: "delete", stamp});

      assert.deepStrictEqual(
        Overlay.foldTargetIds(TODO, "tags", "t1", new Set(["g1"])),
        new Set(),
      );
    });

    it("applies only the edges naming the row, when its batch names others too", () => {
      pushed(addEdge(), addEdge({entity_id: "t2", target_id: "g9"}));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(TODO, "tags", "t1", new Set(["g1"])),
        new Set(["g1", "g2"]),
      );
    });

    it("passes over an edge whose source is another row", () => {
      pushed(addEdge({entity_id: "t2"}));

      const held = new Set(["g1"]);

      assert.strictEqual(Overlay.foldTargetIds(TODO, "tags", "t1", held), held);
    });

    it("passes over an edge whose frame has already arrived", () => {
      const batch = pushed({
        entity_id: "t1",
        entity_type: TODO,
        op: "add_relationship",
        relationship: "tags",
        stamp,
        target_id: "g2",
      });

      batch.land(new Set([`${TODO} t1`]));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(TODO, "tags", "t1", new Set(["g1"])),
        new Set(["g1"]),
      );
    });

    it("leaves the base set untouched", () => {
      const held = new Set(["g1"]);

      pushed(addEdge());
      Overlay.foldTargetIds(TODO, "tags", "t1", held);

      assert.deepStrictEqual(held, new Set(["g1"]));
    });
  });

  describe("foldTargetIds() of an inverse of a to-many", () => {
    const LABEL = "MyApp.Label";

    beforeEach(() => {
      globalThis.Hologram.sync.model[TODO].relationships.labels = {
        optional: false,
        toMany: true,
        type: LABEL,
      };

      globalThis.Hologram.sync.model[LABEL] = {
        attributes: {id: "id", name: "string"},
        constraints: {},
        defaults: {},
        enumValues: {},
        frameworkFields: [],
        inverses: {
          todos: {
            forward: "labels",
            reference: false,
            sort: [],
            toMany: true,
            type: TODO,
          },
        },
        relationships: {},
        serverOnly: [],
      };

      Model.reset();
    });

    const labelEdge = (overrides = {}) =>
      Object.assign(
        {
          entity_id: "t1",
          entity_type: TODO,
          op: "add_relationship",
          relationship: "labels",
          stamp,
          target_id: "l1",
        },
        overrides,
      );

    it("answers the base itself when no pending write is of the related type", () => {
      const held = new Set(["t2"]);

      assert.strictEqual(
        Overlay.foldTargetIds(LABEL, "todos", "l1", held),
        held,
      );
    });

    it("adds the related row a pending edge to the row comes from", () => {
      pushed(labelEdge());

      assert.deepStrictEqual(
        Overlay.foldTargetIds(LABEL, "todos", "l1", new Set(["t2"])),
        new Set(["t1", "t2"]),
      );
    });

    it("removes the related row a pending deleted edge comes from", () => {
      pushed(labelEdge({op: "delete_relationship"}));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(LABEL, "todos", "l1", new Set(["t1", "t2"])),
        new Set(["t2"]),
      );
    });

    it("removes a related row a pending delete takes away", () => {
      pushed(updateWrite({entity_id: "t2", op: "delete"}));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(LABEL, "todos", "l1", new Set(["t1", "t2"])),
        new Set(["t1"]),
      );
    });

    it("passes over a pending edge to another row", () => {
      pushed(labelEdge({entity_id: "t3", target_id: "l2"}), labelEdge());

      assert.deepStrictEqual(
        Overlay.foldTargetIds(LABEL, "todos", "l1", new Set(["t2"])),
        new Set(["t1", "t2"]),
      );
    });

    it("passes over an edge whose frame has already arrived", () => {
      const batch = pushed(labelEdge());

      batch.land(new Set([`${TODO} t1`]));

      assert.deepStrictEqual(
        Overlay.foldTargetIds(LABEL, "todos", "l1", new Set(["t2"])),
        new Set(["t2"]),
      );
    });
  });

  describe("names()", () => {
    it("answers for the rows a batch's writes name, and no others", () => {
      pushed(createWrite());

      assert.isTrue(Overlay.names(TODO, "t1"));
      assert.isFalse(Overlay.names(TODO, "t2"));
      assert.isFalse(Overlay.names("MyApp.Other", "t1"));
    });
  });

  describe("promote()", () => {
    beforeEach(() => {
      LocalDatabase.reset();
    });

    afterEach(() => {
      LocalDatabase.reset();
    });

    describe("a cancel of a job", () => {
      const endedAt = "2026-01-01T00:00:05.000000Z";

      const replacementEntry = (status, revision) => ({
        ended_at: endedAt,
        status,
        $revisions: {ended_at: revision, status: revision},
      });

      beforeEach(() => {
        declareJob();
      });

      // The cancel won, or the job ended first.
      for (const status of ["cancelled", "done"]) {
        it(`files the status and the end time the answer names, when it is ${status}`, () => {
          LocalDatabase.putRow(JOB, jobRow());

          const batch = pushed(cancelWrite());

          Overlay.promote(batch, {0: replacementEntry(status, 20)});

          assert.deepEqual(
            LocalDatabase.baseRow(JOB, "j1"),
            jobRow({
              ended_at: endedAt,
              status,
              $revisions: {attempt: 10, ended_at: 20, label: 10, status: 20},
            }),
          );

          assert.isFalse(Overlay.names(JOB, "j1"));
        });
      }

      it("shows the job as done once its frame lands under the pending cancel", () => {
        LocalDatabase.putRow(JOB, jobRow());
        pushed(cancelWrite());

        const shown = () =>
          Overlay.foldRow(JOB, "j1", LocalDatabase.baseRow(JOB, "j1")).status;

        assert.strictEqual(shown(), "cancelled");

        LocalDatabase.putRow(JOB, jobRow({status: "done"}));

        assert.strictEqual(shown(), "done");
      });

      it("leaves the base alone when the answer names nothing kept", () => {
        LocalDatabase.putRow(JOB, jobRow());

        const batch = pushed(cancelWrite());

        Overlay.promote(batch, {});

        assert.deepEqual(LocalDatabase.baseRow(JOB, "j1"), jobRow());
        assert.isFalse(Overlay.names(JOB, "j1"));
      });

      // Such as the replayed answer of a cancel, after the job was put back in the queue.
      it("leaves a base that has moved past the answer", () => {
        const row = jobRow({
          status: "queued",
          $revisions: {attempt: 10, ended_at: 30, label: 10, status: 30},
        });

        LocalDatabase.putRow(JOB, row);

        const batch = pushed(cancelWrite());

        Overlay.promote(batch, {0: replacementEntry("cancelled", 20)});

        assert.deepEqual(LocalDatabase.baseRow(JOB, "j1"), row);
      });

      it("files nothing for a job the base no longer holds", () => {
        const batch = pushed(cancelWrite());

        Overlay.promote(batch, {0: replacementEntry("cancelled", 20)});

        assert.deepStrictEqual(Object.keys(LocalDatabase.baseTable(JOB)), []);
      });

      it("files a job created in the same batch as the answer names it", () => {
        const batch = pushed(
          createWrite({
            entity_id: "j1",
            entity_type: JOB,
            new_data: {label: "a"},
          }),
          cancelWrite(),
        );

        Overlay.promote(batch, {1: replacementEntry("cancelled", stamp + 1)});

        const row = LocalDatabase.baseRow(JOB, "j1");

        assert.strictEqual(row.label, "a");
        assert.strictEqual(row.status, "cancelled");
        assert.strictEqual(row.ended_at, endedAt);
        assert.strictEqual(row.$revisions.status, stamp + 1);
      });
    });

    describe("a delete the answer kept the row of", () => {
      it("leaves the row standing when its revisions are below the delete's stamp", () => {
        const row = base();

        LocalDatabase.putRow(TODO, row);

        const batch = pushed({
          entity_id: "t1",
          entity_type: TODO,
          op: "delete",
          stamp,
        });

        Overlay.promote(batch, {0: row});

        assert.deepEqual(LocalDatabase.baseRow(TODO, "t1"), row);
        assert.isFalse(Overlay.names(TODO, "t1"));
      });
    });

    // A delete that lost, answered with no row because a later delete of the batch took it.
    it("takes the row away under a dropped delete answered with nothing", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed(
        {entity_id: "t1", entity_type: TODO, op: "delete", stamp: 5},
        {entity_id: "t1", entity_type: TODO, op: "delete", stamp},
      );

      Overlay.promote(
        batch,
        {},
        {overriddenValues: {0: {done: null, title: null}}},
      );

      assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
      assert.isFalse(Overlay.names(TODO, "t1"));
    });

    describe("a write the answer withholds", () => {
      const withheld = {0: {$withheld: true}};

      it("leaves a held row standing under a delete", () => {
        const row = base();

        LocalDatabase.putRow(TODO, row);

        const batch = pushed({
          entity_id: "t1",
          entity_type: TODO,
          op: "delete",
          stamp,
        });

        Overlay.promote(batch, withheld);

        assert.deepEqual(LocalDatabase.baseRow(TODO, "t1"), row);
        assert.isFalse(Overlay.names(TODO, "t1"));
      });

      it("files nothing, leaves a held row alone and takes the layer away", () => {
        const held = base({id: "t2", title: "Held", title$sort: "held"});

        LocalDatabase.putRow(TODO, held);

        const batch = pushed(createWrite(), createWrite({entity_id: "t2"}));

        Overlay.promote(batch, {0: {$withheld: true}, 1: {$withheld: true}});

        assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
        assert.deepEqual(LocalDatabase.baseRow(TODO, "t2"), held);
        assert.isFalse(Overlay.names(TODO, "t1"));
      });

      it("records nothing for a pending fill", () => {
        const batch = pushed(createWrite());

        batch.seal(3);

        Overlay.promote(batch, withheld, {fillPending: true});

        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });

      it("still promotes the batch's other writes", () => {
        const batch = pushed(createWrite(), createWrite({entity_id: "t2"}));

        Overlay.promote(batch, withheld);

        assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
        assert.isNotNull(LocalDatabase.baseRow(TODO, "t2"));
      });
    });

    describe("while a fill is pending", () => {
      const sealedCreate = (seq, overrides = {}) => {
        const batch = pushed(createWrite(overrides));

        batch.seal(seq);

        return batch;
      };

      it("leaves a filed create for its type's marker to judge", () => {
        Overlay.promote(sealedCreate(3), {}, {fillPending: true});

        assert.deepEqual(LocalDatabase.carriedEntries(), [[TODO, "t1"]]);

        LocalDatabase.markTypesSynced([TODO], 3);

        assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
      });

      it("records the batch's number with the row", () => {
        Overlay.promote(sealedCreate(4), {}, {fillPending: true});

        LocalDatabase.markTypesSynced([TODO], 3);

        assert.isNotNull(LocalDatabase.baseRow(TODO, "t1"));
      });

      // A role grant made twice is answered with the stored row, which the answer files itself.
      it("leaves a create the answer filed whole for its marker", () => {
        const replacementValues = {0: base({$revisions: {}, title: "stored"})};

        Overlay.promote(sealedCreate(3), replacementValues, {
          fillPending: true,
        });

        assert.deepEqual(LocalDatabase.carriedEntries(), [[TODO, "t1"]]);
      });

      it("doesn't record a create over a row the base holds", () => {
        LocalDatabase.putRow(TODO, base());
        LocalDatabase.markCarried(TODO, "t1");

        Overlay.promote(sealedCreate(4), {}, {fillPending: true});
        LocalDatabase.markTypesSynced([TODO], 3);

        assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
      });

      // Past its marker, a batch the fill read was landed, so this one committed after the read and
      // its session has yet to judge it. Nothing may store the row until then.
      it("keeps a create answered after its type's marker carried until the fill ends", () => {
        LocalDatabase.markTypesSynced([TODO], 3);

        Overlay.promote(sealedCreate(4), {}, {fillPending: true});

        assert.isNotNull(LocalDatabase.baseRow(TODO, "t1"));
        assert.deepEqual(LocalDatabase.carriedEntries(), [[TODO, "t1"]]);

        LocalDatabase.markAllSynced();

        assert.isNotNull(LocalDatabase.baseRow(TODO, "t1"));
        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });

      it("doesn't record a landed create", () => {
        const batch = sealedCreate(3);

        batch.land(new Set([`${TODO} t1`]));

        Overlay.promote(batch, {}, {fillPending: true});

        assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });

      it("doesn't record a write that isn't a create", () => {
        LocalDatabase.putRow(TODO, base());

        const batch = pushed(updateWrite({new_data: {title: "changed"}}));

        batch.seal(3);

        Overlay.promote(batch, {}, {fillPending: true});

        assert.deepEqual(LocalDatabase.carriedEntries(), []);
      });
    });

    // A client coming back holds a place, and its session judges the batches it missed.
    it("doesn't leave a filed create for a marker when no fill is pending", () => {
      const batch = pushed(createWrite());

      batch.seal(3);

      Overlay.promote(batch, {});

      assert.isNotNull(LocalDatabase.baseRow(TODO, "t1"));
      assert.deepEqual(LocalDatabase.carriedEntries(), []);
    });

    // The frame carrying this write has already been applied, so the base holds the row as the
    // server left it. Folding the write in again would add the move a second time and write that
    // number down for good - no later frame corrects it, because the server has nothing new to
    // say about a row nothing has touched since.
    it("does not promote a write whose frame has already arrived", () => {
      LocalDatabase.putRow(TODO, base({votes: 5}));

      const batch = pushed(
        updateWrite({attribute_ops: {votes: {increment: 2}}}),
      );
      batch.land(new Set([`${TODO} t1`]));

      Overlay.promote(batch, {});

      assert.equal(LocalDatabase.baseRow(TODO, "t1").votes, 5);
    });

    describe("a write the page's row includes", () => {
      const included = (write) => {
        const batch = pushed(write);
        batch.include(new Set([`${TODO} t1`]));

        return batch;
      };

      const older = (overrides = {}) =>
        base({title: "older", title$sort: "older", votes: 5, ...overrides});

      it("moves its values over older ones and leaves its counters out", () => {
        LocalDatabase.putRow(TODO, older());

        const batch = included(
          updateWrite({
            attribute_ops: {votes: {increment: 2}},
            new_data: {title: "Mine"},
          }),
        );

        Overlay.promote(batch, {});

        assert.deepStrictEqual(
          LocalDatabase.baseRow(TODO, "t1"),
          older({
            title: "Mine",
            title$sort: "mine",
            $revisions: {done: 10, project_id: 10, title: stamp, votes: 10},
          }),
        );
      });

      it("takes the value the server kept where its own lost", () => {
        LocalDatabase.putRow(TODO, older());

        const batch = included(updateWrite({new_data: {title: "Mine"}}));

        Overlay.promote(
          batch,
          {0: {title: "Theirs", $revisions: {title: stamp + 1}}},
          {overriddenValues: {0: {title: "Mine"}}},
        );

        assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Theirs");
      });

      // The patch's value is newer than the write and older than the one that won.
      it("takes the value the server kept over one its own loses to", () => {
        LocalDatabase.putRow(
          TODO,
          older({
            $revisions: {
              done: 10,
              project_id: 10,
              title: stamp + 1,
              votes: 10,
            },
          }),
        );

        const batch = included(
          updateWrite({
            attribute_ops: {votes: {increment: 2}},
            new_data: {title: "Mine"},
          }),
        );

        Overlay.promote(
          batch,
          {0: {title: "Theirs", $revisions: {title: stamp + 2}}},
          {overriddenValues: {0: {title: "Mine"}}},
        );

        const row = LocalDatabase.baseRow(TODO, "t1");

        assert.equal(row.title, "Theirs");
        assert.equal(row.votes, 5);
      });

      it("leaves the row alone when it has the value the server kept", () => {
        const row = base({
          title: "Theirs",
          $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
        });

        LocalDatabase.putRow(TODO, row);

        Overlay.promote(
          included(updateWrite({new_data: {title: "Mine"}})),
          {0: {title: "Theirs", $revisions: {title: stamp + 1}}},
          {overriddenValues: {0: {title: "Mine"}}},
        );

        assert.strictEqual(LocalDatabase.baseRow(TODO, "t1"), row);
      });

      for (const [what, write] of [
        ["whose values the row has", updateWrite({new_data: {title: "Mine"}})],
        [
          "that only moves a counter",
          updateWrite({attribute_ops: {votes: {increment: 2}}}),
        ],
        ["that deletes the row", {...updateWrite(), op: "delete"}],
      ]) {
        it(`leaves the row alone for one ${what}`, () => {
          const row = base({
            title: "Mine",
            $revisions: {done: 10, project_id: 10, title: stamp, votes: 10},
          });

          LocalDatabase.putRow(TODO, row);

          Overlay.promote(included(write), {});

          assert.strictEqual(LocalDatabase.baseRow(TODO, "t1"), row);
        });
      }

      it("files nothing for a row the base no longer holds", () => {
        Overlay.promote(included(updateWrite({new_data: {title: "Mine"}})), {});

        assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
      });
    });

    it("leaves a column that lost with no value sent back as the base holds it", () => {
      LocalDatabase.putRow(TODO, base({title: "stored"}));

      const batch = pushed(updateWrite({new_data: {title: "refused"}}));

      Overlay.promote(batch, {}, {overriddenValues: {0: {title: "refused"}}});

      assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "stored");
    });

    it("still promotes the columns of the write that weren't dropped", () => {
      LocalDatabase.putRow(TODO, base({title: "stored", votes: 1}));

      const batch = pushed(
        updateWrite({new_data: {title: "refused", votes: 2}}),
      );

      Overlay.promote(batch, {}, {overriddenValues: {0: {title: "refused"}}});

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.title, "stored");
      assert.equal(row.votes, 2);
    });

    it("leaves out a dropped amount and still moves the counters that weren't dropped", () => {
      LocalDatabase.putRow(TODO, base({score: 1, votes: 1}));

      const batch = pushed(
        updateWrite({
          attribute_ops: {score: {increment: 5}, votes: {increment: 2}},
        }),
      );

      Overlay.promote(
        batch,
        {},
        {overriddenValues: {0: {$attribute_ops: {score: {increment: 5}}}}},
      );

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.score, 1);
      assert.equal(row.votes, 3);
    });

    it("still moves the counters of a write with a dropped value", () => {
      LocalDatabase.putRow(TODO, base({title: "stored", votes: 1}));

      const batch = pushed(
        updateWrite({
          attribute_ops: {votes: {increment: 2}},
          new_data: {title: "refused"},
        }),
      );

      Overlay.promote(batch, {}, {overriddenValues: {0: {title: "refused"}}});

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.title, "stored");
      assert.equal(row.votes, 3);
    });

    it("leaves out a dropped column named like an inherited property", () => {
      LocalDatabase.putRow(
        TODO,
        base({$revisions: {constructor: 1}, constructor: "stored"}),
      );

      const batch = pushed(updateWrite({new_data: {constructor: "refused"}}));

      Overlay.promote(
        batch,
        {},
        {overriddenValues: {0: {constructor: "refused"}}},
      );

      assert.equal(LocalDatabase.baseRow(TODO, "t1").constructor, "stored");
    });

    it("lands a write on a column named like an inherited property", () => {
      LocalDatabase.putRow(TODO, base({constructor: "stored"}));

      const batch = pushed(updateWrite({new_data: {constructor: "written"}}));

      Overlay.promote(batch, {});

      assert.equal(LocalDatabase.baseRow(TODO, "t1").constructor, "written");
    });

    it("takes a value sent back for a column named like an inherited property", () => {
      LocalDatabase.putRow(TODO, base({constructor: "stored"}));

      const batch = pushed(updateWrite({new_data: {constructor: "lost"}}));

      Overlay.promote(
        batch,
        {
          0: {
            constructor: "winner",
            $revisions: {constructor: Number.MAX_SAFE_INTEGER},
          },
        },
        {overriddenValues: {0: {constructor: "lost"}}},
      );

      assert.equal(LocalDatabase.baseRow(TODO, "t1").constructor, "winner");
    });

    // The server answers the lost column less the later amount, at the revision the batch left it.
    it("lands a later increment and skips a later set on a value sent back for a dropped column", () => {
      LocalDatabase.putRow(TODO, base({votes: 3}));

      const batch = pushed(
        updateWrite({new_data: {votes: 9}, stamp: 5}),
        updateWrite({attribute_ops: {votes: {increment: 2}}, stamp: 5}),
        updateWrite({new_data: {votes: 20}}),
      );

      Overlay.promote(
        batch,
        {0: {votes: 18, $revisions: {votes: stamp}}},
        {overriddenValues: {0: {votes: 9}}},
      );

      assert.equal(LocalDatabase.baseRow(TODO, "t1").votes, 20);
    });

    it("takes the value the server sent back for a dropped column", () => {
      LocalDatabase.putRow(TODO, base({title: "stored"}));

      const batch = pushed(updateWrite({new_data: {title: "lost"}}));

      Overlay.promote(
        batch,
        {0: {title: "winner", $revisions: {title: Number.MAX_SAFE_INTEGER}}},
        {overriddenValues: {0: {title: "lost"}}},
      );

      assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "winner");
    });

    describe("of an edge an inverse of a to-many reads", () => {
      const LABEL = "MyApp.Label";

      beforeEach(() => {
        globalThis.Hologram.sync.model[TODO].relationships.labels = {
          optional: false,
          toMany: true,
          type: LABEL,
        };

        globalThis.Hologram.sync.model[LABEL] = {
          attributes: {id: "id", name: "string"},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          inverses: {
            todos: {
              forward: "labels",
              reference: false,
              sort: [],
              toMany: true,
              type: TODO,
            },
          },
          relationships: {},
          serverOnly: [],
        };

        Model.reset();

        LocalDatabase.putRow(TODO, base());
        LocalDatabase.putRow(LABEL, {id: "l1", name: "Urgent"});
      });

      const labelEdge = (op, overrides = {}) =>
        Object.assign(
          {
            entity_id: "t1",
            entity_type: TODO,
            op,
            relationship: "labels",
            stamp,
            target_id: "l1",
          },
          overrides,
        );

      // The label left while the batch waited, and sync tells nothing of a pair naming a row the
      // client doesn't hold, so a pair filed here would stay.
      it("files neither side of a pair whose target the base doesn't hold", () => {
        LocalDatabase.deleteRow(LABEL, "l1");
        LocalDatabase.replaceFacts(LABEL, "todos", "l1", ["t2"]);

        Overlay.promote(pushed(labelEdge("add_relationship")), {});

        assert.isFalse(LocalDatabase.hasFacts(TODO, "labels", "t1"));

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(LABEL, "todos", "l1"),
          new Set(["t2"]),
        );
      });

      it("files neither side of a pair whose source the base doesn't hold", () => {
        LocalDatabase.replaceFacts(LABEL, "todos", "l1", ["t2"]);
        LocalDatabase.deleteRow(TODO, "t1");

        Overlay.promote(pushed(labelEdge("add_relationship")), {});

        assert.isFalse(LocalDatabase.hasFacts(TODO, "labels", "t1"));

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(LABEL, "todos", "l1"),
          new Set(["t2"]),
        );
      });

      it("files a pair to a row the batch created, but not to one a marker ruled out", () => {
        const create = (id) =>
          createWrite({
            entity_id: id,
            entity_type: LABEL,
            new_data: {name: "New"},
          });

        const batch = pushed(
          create("l2"),
          create("l3"),
          labelEdge("add_relationship", {target_id: "l2"}),
          labelEdge("add_relationship", {target_id: "l3"}),
        );

        batch.syncedWriteIndexes.add(1);

        Overlay.promote(batch, {});

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(TODO, "labels", "t1"),
          new Set(["l2"]),
        );
      });

      it("passes over a dropped edge and still files the batch's other ones", () => {
        LocalDatabase.putRow(LABEL, {id: "l2", name: "Later"});
        LocalDatabase.putRow(LABEL, {id: "l3", name: "Held"});
        LocalDatabase.addFact(TODO, "labels", "t1", "l3");

        const batch = pushed(
          labelEdge("add_relationship"),
          labelEdge("add_relationship", {target_id: "l2"}),
          labelEdge("delete_relationship", {target_id: "l3"}),
        );

        Overlay.promote(
          batch,
          {},
          {overriddenValues: {0: {labels: "l1"}, 2: {labels: "l3"}}},
        );

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(TODO, "labels", "t1"),
          new Set(["l2", "l3"]),
        );

        assert.isFalse(Overlay.names(TODO, "t1"));
      });

      it("judges only a pair whose target type the model names", () => {
        globalThis.Hologram.sync.model[TODO].relationships.notes = {
          optional: false,
          toMany: true,
          type: "MyApp.Note",
        };

        Model.reset();

        LocalDatabase.deleteRow(LABEL, "l1");

        Overlay.promote(
          pushed(
            labelEdge("add_relationship"),
            labelEdge("add_relationship", {
              relationship: "notes",
              target_id: "n1",
            }),
          ),
          {},
        );

        assert.isFalse(LocalDatabase.hasFacts(TODO, "labels", "t1"));

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(TODO, "notes", "t1"),
          new Set(["n1"]),
        );
      });

      // The answer can land before the frame carrying the same edge on the label, and the label's
      // set would lose the row in between if only the to-many's own facts moved.
      it("promotes a confirmed edge into the ids filed for the inverse", () => {
        LocalDatabase.replaceFacts(LABEL, "todos", "l1", ["t2"]);

        Overlay.promote(pushed(labelEdge("add_relationship")), {});

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(LABEL, "todos", "l1"),
          new Set(["t2", "t1"]),
        );

        // The frame carrying the same edge lands afterwards and changes nothing.
        LocalDatabase.addFact(LABEL, "todos", "l1", "t1");

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(LABEL, "todos", "l1"),
          new Set(["t2", "t1"]),
        );
      });

      it("keeps the target's log seq when the inverse holds the confirmed edge already", () => {
        LocalDatabase.replaceFacts(LABEL, "todos", "l1", ["t1"]);
        LocalDatabase.noteLogSeq(LABEL, "l1", 5);

        Overlay.promote(pushed(labelEdge("add_relationship")), {});

        assert.equal(LocalDatabase.logSeq(LABEL, "l1"), 5);
      });

      it("promotes a confirmed deleted edge out of the ids filed for the inverse", () => {
        LocalDatabase.replaceFacts(LABEL, "todos", "l1", ["t1", "t2"]);

        Overlay.promote(pushed(labelEdge("delete_relationship")), {});

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(LABEL, "todos", "l1"),
          new Set(["t2"]),
        );

        LocalDatabase.deleteFact(LABEL, "todos", "l1", "t1");

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds(LABEL, "todos", "l1"),
          new Set(["t2"]),
        );
      });

      it("files nothing for an inverse whose ids were never filed", () => {
        Overlay.promote(pushed(labelEdge("add_relationship")), {});

        assert.isFalse(LocalDatabase.hasFacts(LABEL, "todos", "l1"));
      });
    });

    it("promotes a write no frame has carried", () => {
      LocalDatabase.putRow(TODO, base({votes: 5}));

      const batch = pushed(
        updateWrite({attribute_ops: {votes: {increment: 2}}}),
      );

      Overlay.promote(batch, {});

      assert.equal(LocalDatabase.baseRow(TODO, "t1").votes, 7);
    });

    it("files the later updated_at the base holds over the write's", () => {
      LocalDatabase.putRow(TODO, base());

      Overlay.promote(pushed(updateWrite({new_data: {title: "Ship it"}})), {});

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.title, "Ship it");
      assert.equal(row.updated_at, "2026-01-01T00:00:00.000000Z");
    });

    // The answer to a create the server did not perform - a role grant already held - carries
    // the stored row whole. Nothing is in the base under the id, and the write's own values are
    // this client's guess: the answer's row is what lands, not the guess.
    it("lands a create's kept row when the base holds none", () => {
      const batch = pushed(createWrite());

      Overlay.promote(batch, {
        0: {
          created_at: "2026-02-02T00:00:00.000000Z",
          done: true,
          id: "t1",
          project_id: "p9",
          title: "Theirs",
          updated_at: "2026-02-02T00:00:00.000000Z",
          votes: 9,
          $revisions: {done: 4, project_id: 4, title: 4, votes: 4},
        },
      });

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.title, "Theirs");
      assert.equal(row.title$sort, "theirs");
      assert.equal(row.votes, 9);
      assert.equal(row.created_at, "2026-02-02T00:00:00.000000Z");
      assert.deepStrictEqual(row.$revisions, {
        done: 4,
        project_id: 4,
        title: 4,
        votes: 4,
      });
    });

    describe("the numbers of a create's kept row", () => {
      const replacementValues = {
        0: {
          created_at: "2026-02-02T00:00:00.000000Z",
          done: true,
          id: "t1",
          project_id: "p9",
          server_created_seq: 70,
          server_updated_seq: 170,
          title: "Theirs",
          updated_at: "2026-02-02T00:00:00.000000Z",
          votes: 9,
          $revisions: {done: 4, project_id: 4, title: 4, votes: 4},
        },
      };

      const numbers = () => {
        const row = LocalDatabase.baseRow(TODO, "t1");

        return [row.server_created_seq, row.server_updated_seq];
      };

      it("lands final ones and holds back the others when the answer names the digest held", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(100);

        Overlay.promote(pushed(createWrite()), replacementValues, {
          syncTokensDigest: "digest-1",
        });

        assert.deepStrictEqual(numbers(), [70, null]);

        LocalDatabase.raiseFinal(200);

        assert.deepStrictEqual(numbers(), [70, 170]);
      });

      it("drops them when the answer names another digest", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(100);

        Overlay.promote(pushed(createWrite()), replacementValues, {
          syncTokensDigest: "digest-2",
        });

        assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Theirs");
        assert.deepStrictEqual(numbers(), [null, null]);

        LocalDatabase.raiseFinal(200);

        assert.deepStrictEqual(numbers(), [null, null]);
      });

      it("drops them when the answer names no digest", () => {
        LocalDatabase.adoptSyncTokensDigest("digest-1");
        LocalDatabase.raiseFinal(200);

        Overlay.promote(pushed(createWrite()), replacementValues);

        assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Theirs");
        assert.deepStrictEqual(numbers(), [null, null]);
      });

      it("drops them when the answer names a digest and none is held", () => {
        LocalDatabase.raiseFinal(200);

        Overlay.promote(pushed(createWrite()), replacementValues, {
          syncTokensDigest: "digest-1",
        });

        assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Theirs");
        assert.deepStrictEqual(numbers(), [null, null]);
      });

      it("lands them when the answer names no digest and none is held", () => {
        LocalDatabase.raiseFinal(200);

        Overlay.promote(pushed(createWrite()), replacementValues);

        assert.deepStrictEqual(numbers(), [70, 170]);
      });
    });

    // The frame-first order: the row is already in the base, and the answer's whole row goes
    // through the same per-column absorb any entry does.
    it("still absorbs a create's kept columns into a base row that exists", () => {
      LocalDatabase.putRow(TODO, base({title: "Frame"}));

      const batch = pushed(createWrite());

      Overlay.promote(batch, {
        0: Object.assign(base({title: "Theirs"}), {
          $revisions: {done: 10, project_id: 10, title: 11, votes: 10},
        }),
      });

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.title, "Theirs");
      assert.equal(row.$revisions.title, 11);
    });

    // An update's entry names columns, never a row - with nothing in the base to put them on,
    // there is nothing to do, and no row appears.
    it("leaves an update's entry alone when the base holds no row", () => {
      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));

      Overlay.promote(batch, {
        0: {title: "Theirs", $revisions: {title: stamp + 1}},
      });

      // The whole table, not the one id: an entry with no id that was wrongly filed lands under
      // the key "undefined", where a read of "t1" would never see it.
      assert.deepStrictEqual(Object.keys(LocalDatabase.baseTable(TODO)), []);
    });

    it("files the value a lost column kept, with its revision", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));

      Overlay.promote(batch, {
        0: {title: "Theirs", $revisions: {title: stamp + 1}},
      });

      const row = LocalDatabase.baseRow(TODO, "t1");

      assert.equal(row.title, "Theirs");
      assert.equal(row.$revisions.title, stamp + 1);
      assert.equal(row.title$sort, "theirs");
    });

    it("holds a kept big integer as a BigInt", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed(updateWrite({new_data: {votes: 1}}));

      Overlay.promote(batch, {
        0: {votes: "9007199254740993", $revisions: {votes: stamp + 1}},
      });

      assert.strictEqual(
        LocalDatabase.baseRow(TODO, "t1").votes,
        9007199254740993n,
      );
    });

    // A resend of a batch already applied is answered from the record, so an answer can be older
    // than what frames have delivered since - taking it whole would walk the row backwards.
    it("leaves a base that has moved past what the answer kept", () => {
      LocalDatabase.putRow(
        TODO,
        base({
          title: "Newer still",
          $revisions: {done: 10, project_id: 10, title: stamp + 5, votes: 10},
        }),
      );

      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));

      Overlay.promote(batch, {
        0: {title: "Theirs", $revisions: {title: stamp + 1}},
      });

      assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Newer still");
    });

    // The client has been told to let the row go, and filing it again would put back a row the
    // server says is not this client's to have.
    it("passes over what was kept for a row the base no longer holds", () => {
      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));

      Overlay.promote(batch, {
        0: {title: "Theirs", $revisions: {title: stamp + 1}},
      });

      assert.isNull(LocalDatabase.baseRow(TODO, "t1"));
    });

    // The row the answer describes is what puts back the copy the fold took away - and absorbing
    // it first is what makes the delete's own fold answer correctly, since the row now carries a
    // revision above the delete's stamp.
    it("keeps a row whose delete lost, as the answer describes it", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed({
        entity_id: "t1",
        entity_type: TODO,
        op: "delete",
        stamp,
      });

      Overlay.promote(batch, {
        0: {
          done: false,
          id: "t1",
          title: "Theirs",
          $revisions: {done: 10, project_id: 10, title: stamp + 1, votes: 10},
        },
      });

      assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Theirs");
    });

    it("lifts the clock past the revisions the answer names", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));

      Overlay.promote(batch, {
        0: {title: "Theirs", $revisions: {title: stamp + 1}},
      });

      assert.isAbove(Clock.stamp(), stamp + 1);
    });

    it("files what a write set when the answer names nothing kept", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));

      Overlay.promote(batch, {});

      assert.equal(LocalDatabase.baseRow(TODO, "t1").title, "Mine");
    });

    it("drops the batch's layer either way", () => {
      LocalDatabase.putRow(TODO, base());

      const batch = pushed(updateWrite({new_data: {title: "Mine"}}));
      batch.land(new Set([`${TODO} t1`]));

      Overlay.promote(batch, {});

      assert.isFalse(Overlay.names(TODO, "t1"));
    });
  });

  describe("insert()", () => {
    const sealed = (seq, write) => {
      const batch = new Batch("todos");

      batch.append(write);
      batch.seal(seq);

      return batch;
    };

    const update = (title) =>
      updateWrite({new_data: {title}, stamp: stamp + 1});

    // A write folds onto what the writes before it left, so an update folded ahead of the create
    // it edits finds no row.
    it("folds it ahead of a batch with a higher number", () => {
      Overlay.push(sealed(5, update("Fifth")));

      Overlay.insert(sealed(3, createWrite()));

      assert.equal(Overlay.foldRow(TODO, "t1", null).title, "Fifth");
    });

    // An action still open, or a batch waiting for its number, seals after this one.
    it("folds it ahead of a batch that has no number yet", () => {
      pushed(update("Open"));

      Overlay.insert(sealed(3, createWrite()));

      assert.equal(Overlay.foldRow(TODO, "t1", null).title, "Open");
    });

    it("folds it after a batch with a lower number", () => {
      Overlay.push(sealed(2, createWrite()));

      Overlay.insert(sealed(3, update("Third")));

      assert.equal(Overlay.foldRow(TODO, "t1", null).title, "Third");
    });

    // Folded ahead of sequence 2 it finds no row, and after sequence 5 its title wins.
    it("folds it between batches with a lower and a higher number", () => {
      Overlay.push(sealed(2, createWrite()));
      Overlay.push(
        sealed(5, updateWrite({new_data: {title: "Fifth"}, stamp: stamp + 2})),
      );

      Overlay.insert(
        sealed(
          3,
          updateWrite({
            new_data: {done: true, title: "Third"},
            stamp: stamp + 1,
          }),
        ),
      );

      const row = Overlay.foldRow(TODO, "t1", null);

      assert.isTrue(row.done);
      assert.equal(row.title, "Fifth");
    });

    it("folds it when nothing else is held", () => {
      Overlay.insert(sealed(3, createWrite()));

      assert.equal(Overlay.foldRow(TODO, "t1", null).title, "Łódź");
    });
  });

  describe("remove()", () => {
    it("takes the batch's writes out of the fold", () => {
      const batch = pushed(createWrite());

      Overlay.remove(batch);

      assert.isNull(Overlay.foldRow(TODO, "t1", null));
      assert.isFalse(Overlay.names(TODO, "t1"));
    });

    it("leaves the batches it was not given", () => {
      const batch = pushed(updateWrite({new_data: {title: "Second"}}));
      pushed(updateWrite({new_data: {title: "Third"}, stamp: stamp + 1}));

      Overlay.remove(batch);

      assert.equal(Overlay.foldRow(TODO, "t1", base()).title, "Third");
    });
  });

  describe("reset()", () => {
    it("drops every batch", () => {
      pushed(createWrite());

      Overlay.reset();

      assert.isFalse(Overlay.names(TODO, "t1"));
    });
  });
});
