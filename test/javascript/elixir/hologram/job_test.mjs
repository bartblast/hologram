"use strict";

import {
  assert,
  assertBatchLimit,
  assertBoxedError,
  assertWriteRefusedInProcess,
  defineRuntimeGlobals,
  sinon,
} from "../../support/helpers.mjs";

import Batches from "../../../../assets/js/batches.mjs";
import Bitstring from "../../../../assets/js/bitstring.mjs";
import Clock from "../../../../assets/js/clock.mjs";
import * as Elixir_Hologram_DB from "../../../../assets/js/elixir/hologram/db.mjs";
import * as Elixir_Hologram_Job from "../../../../assets/js/elixir/hologram/job.mjs";
import * as Elixir_Hologram_Query_Stage from "../../../../assets/js/elixir/hologram/query/stage.mjs";
import LocalDatabase from "../../../../assets/js/local_database.mjs";
import Model from "../../../../assets/js/model.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Mirrors the create describes of test/elixir/hologram/job_create_test.exs and the cancel ones of
// job_cancel_test.exs, as far as this tier goes: there is no worker here, so what a job DOES is not
// among them - only that enqueuing one is an ordinary create of its row, and that cancelling one is
// a write asking the server to.
//
// Client-only: it runs against the client's own database and model. test/elixir/hologram/job_create_test.exs
// and job_cancel_test.exs cover the server.
describe("Elixir_Hologram_Job", () => {
  let originalSync;

  const NOTIFY = "MyApp.Jobs.Notify";
  const TASK = "MyApp.Task";
  const USER = "MyApp.User";
  const USER_ID = "0aGJ5mNcXSwoOBqfO8DkYM";
  const JOB_ID = "02wLIRxqmq3AUo6vl2OW3F";
  const ABSENT_ID = "02wLIRxqmq3AUo6vl2OW3G";

  const notify = Type.alias(NOTIFY);
  const task = Type.alias(TASK);

  const cancel = Elixir_Hologram_Job["cancel/1"];
  const cancelById = Elixir_Hologram_Job["cancel/2"];
  const create = Elixir_Hologram_Job["create/2"];
  const createBang = Elixir_Hologram_Job["create!/2"];
  const createWithOpts = Elixir_Hologram_Job["create/3"];

  const NOW_MS = 1_756_100_000_123;
  const STAMP = NOW_MS * 1000;

  let timers;

  const field = (struct, name) => Type.mapGet(struct, Type.atom(name));

  const values = (pairs) =>
    Type.map(pairs.map(([name, value]) => [Type.atom(name), value]));

  const opts = (pairs) =>
    Type.list(
      pairs.map(([name, value]) => Type.tuple([Type.atom(name), value])),
    );

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        [NOTIFY]: {
          attributes: {
            actor_kind: "enum",
            attempt: "integer",
            created_at: "datetime",
            ended_at: "datetime",
            error: "string",
            id: "id",
            reason: "string",
            node: "string",
            scheduled_at: "datetime",
            started_at: "datetime",
            status: "enum",
            updated_at: "datetime",
          },
          // The ones the framework fills, declared the way use Hologram.Job declares them: the
          // actor, the failure record, the node and the times optional, the actor's kind defaulted to
          // :visitor, the attempt count to 0, and the status to :queued.
          constraints: {
            ended_at: {optional: true},
            error: {optional: true},
            node: {optional: true},
            scheduled_at: {optional: true},
            started_at: {optional: true},
          },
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
          operations: [
            "create",
            "delete",
            "grant_role",
            "read",
            "read_roles",
            "revoke_role",
            "update",
          ],
          relationships: {
            actor: {optional: true, toMany: false, type: USER},
          },
          serverOnly: ["error", "node"],
        },
        [TASK]: {
          attributes: {done: "boolean", id: "id", title: "string"},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
      },
    };

    Batches.reset();
    Clock.reset();
    LocalDatabase.reset();
    LocalDatabase.actorEntityId = null;
    Model.reset();

    timers = sinon.useFakeTimers(NOW_MS);
    Batches.open("jobs");
  });

  afterEach(() => {
    timers.restore();
    Batches.reset();
    LocalDatabase.actorEntityId = null;

    globalThis.Hologram.sync = originalSync;
  });

  // Both forms go through the same steps once the job is named, so each case runs over both.
  describe("cancel/1 and cancel/2", () => {
    const putJob = (status) =>
      LocalDatabase.putRow(NOTIFY, {
        actor_id: null,
        actor_kind: "visitor",
        attempt: 1,
        ended_at: null,
        id: JOB_ID,
        reason: "x",
        scheduled_at: null,
        started_at: null,
        status,
        $revisions: {reason: 10, status: 11},
      });

    const jobStruct = (id) => Model.box(NOTIFY, {id, reason: "x"});

    const forms = [
      ["cancel/1", (id) => cancel(jobStruct(id))],
      ["cancel/2", (id) => cancelById(notify, Type.bitstring(id))],
    ];

    const write = {entity_id: JOB_ID, entity_type: NOTIFY, op: "cancel"};

    for (const [name, cancelling] of forms) {
      describe(name, () => {
        it("appends a write naming the job and nothing else, and answers :ok", () => {
          putJob("running");

          assert.deepStrictEqual(cancelling(JOB_ID), Type.atom("ok"));
          assert.deepStrictEqual(Batches.current().writes, [write]);
        });

        it("shows the job as cancelled from then on", () => {
          putJob("running");
          cancelling(JOB_ID);

          const row = LocalDatabase.getRow(NOTIFY, JOB_ID);

          assert.equal(row.status, "cancelled");
          assert.isNull(row.ended_at);
        });

        // The server's status is the one that counts, and the held one can be out of date.
        for (const status of ["done", "failed", "cancelled"]) {
          it(`sends the cancel of a job held as ${status}, which is left as it is`, () => {
            putJob(status);

            assert.deepStrictEqual(cancelling(JOB_ID), Type.atom("ok"));
            assert.deepStrictEqual(Batches.current().writes, [write]);

            assert.equal(LocalDatabase.getRow(NOTIFY, JOB_ID).status, status);
          });
        }

        it("answers {:error, :entity_not_found} for a job this client does not hold, and appends nothing", () => {
          putJob("running");

          assert.deepStrictEqual(
            cancelling(ABSENT_ID),
            Type.tuple([Type.atom("error"), Type.atom("entity_not_found")]),
          );

          assert.deepStrictEqual(Batches.current().writes, []);
        });

        it("refuses a job this client does not hold, of a type sync never sends", () => {
          globalThis.Hologram.sync.syncedTypes = [];

          assertBoxedError(
            () => cancelling(ABSENT_ID),
            "Hologram.MisuseError",
            `cannot cancel ${NOTIFY} - browser code never names it, so sync never sends its rows - name the entity type as written in browser code, or cancel it in a command`,
          );

          assert.deepStrictEqual(Batches.current().writes, []);
        });

        it("answers {:error, :entity_not_found} for a job this client does not hold, of a type sync sends", () => {
          globalThis.Hologram.sync.syncedTypes = [NOTIFY];

          assert.deepStrictEqual(
            cancelling(ABSENT_ID),
            Type.tuple([Type.atom("error"), Type.atom("entity_not_found")]),
          );
        });

        it("cancels a held job of a type sync never sends", () => {
          globalThis.Hologram.sync.syncedTypes = [];
          putJob("running");

          assert.deepStrictEqual(cancelling(JOB_ID), Type.atom("ok"));
        });

        it("answers {:error, :entity_not_found} for a job deleted earlier in the action", () => {
          putJob("running");
          Elixir_Hologram_DB["delete/2"](notify, Type.bitstring(JOB_ID));

          assert.deepStrictEqual(
            cancelling(JOB_ID),
            Type.tuple([Type.atom("error"), Type.atom("entity_not_found")]),
          );

          assert.equal(Batches.current().writes.length, 1);
        });

        it("raises when no action is open", () => {
          putJob("running");
          Batches.reset();

          assertBoxedError(
            () => cancelling(JOB_ID),
            "Hologram.MisuseError",
            "cancel was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
          );
        });

        it("raises when no action is open, for a job this client does not hold", () => {
          Batches.reset();

          assertBoxedError(
            () => cancelling(ABSENT_ID),
            "Hologram.MisuseError",
            "cancel was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
          );
        });

        it("raises for a malformed id, and appends nothing", () => {
          assertBoxedError(
            () => cancelling("constructor"),
            "Hologram.MisuseError",
            'invalid id "constructor" - entity ids are strings of 22 base62 characters',
          );

          assert.deepStrictEqual(Batches.current().writes, []);
        });

        it("raises when the write takes the batch over its size limit", () => {
          putJob("running");

          assertBatchLimit(() => cancelling(JOB_ID));
        });

        it("raises in a spawned process", () => {
          putJob("running");

          assertWriteRefusedInProcess(() => cancelling(JOB_ID), "cancel");
        });
      });
    }

    it("cancels a job enqueued earlier in the action", () => {
      const job = Type.tupleGet(
        create(notify, values([["reason", Type.bitstring("x")]])),
        1,
      );

      const id = Bitstring.toText(field(job, "id"));

      assert.deepStrictEqual(cancel(job), Type.atom("ok"));

      assert.deepStrictEqual(Batches.current().writes[1], {
        entity_id: id,
        entity_type: NOTIFY,
        op: "cancel",
      });

      assert.equal(LocalDatabase.getRow(NOTIFY, id).status, "cancelled");
    });

    it("raises for a struct that is not a job", () => {
      assertBoxedError(
        () => cancel(Model.box(TASK, {done: false, id: JOB_ID, title: "x"})),
        "Hologram.MisuseError",
        "MyApp.Task is not a job type - Job.cancel takes a module defined with use Hologram.Job",
      );
    });

    it("raises for a struct that is not an entity", () => {
      assertBoxedError(
        () => cancel(Type.struct("MyApp.Point", [])),
        "Hologram.MisuseError",
        "MyApp.Point is not a job type - Job.cancel takes a module defined with use Hologram.Job",
      );
    });

    it("raises for a value that is not a struct", () => {
      assertBoxedError(
        () => cancel(Type.bitstring("x")),
        "Hologram.MisuseError",
        'cancel takes a job struct, got: "x"',
      );
    });

    it("raises for a module that is not a job type", () => {
      assertBoxedError(
        () => cancelById(task, Type.bitstring(JOB_ID)),
        "Hologram.MisuseError",
        "MyApp.Task is not a job type - Job.cancel takes a module defined with use Hologram.Job",
      );
    });

    it("raises for a value that is not a module at all", () => {
      assertBoxedError(
        () => cancelById(Type.bitstring("x"), Type.bitstring(JOB_ID)),
        "Hologram.MisuseError",
        '"x" is not a job type - Job.cancel takes a module defined with use Hologram.Job',
      );
    });

    // trust is the server's authority, so a trusted cancel belongs in server code.
    it("never gets a trusted job, since trust/1 raises", () => {
      assertBoxedError(
        () => cancel(Elixir_Hologram_Query_Stage["trust/1"](jobStruct(JOB_ID))),
        "Hologram.MisuseError",
        "trust is the server's authority - a client cannot claim it",
      );
    });
  });

  describe("create/2 and create/3", () => {
    it("appends an ordinary create of the job's row", () => {
      const result = create(notify, values([["reason", Type.bitstring("x")]]));

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));

      const [write] = Batches.current().writes;

      assert.equal(write.op, "create");
      assert.equal(write.entity_type, NOTIFY);
      assert.equal(write.stamp, STAMP);
      assert.deepStrictEqual(write.new_data, {reason: "x"});
    });

    it("leaves the framework's own attributes out of the write", () => {
      create(notify, values([["reason", Type.bitstring("x")]]));

      const [write] = Batches.current().writes;

      assert.notProperty(write.new_data, "actor_id");
      assert.notProperty(write.new_data, "actor_kind");
      assert.notProperty(write.new_data, "attempt");
      assert.notProperty(write.new_data, "ended_at");
      assert.notProperty(write.new_data, "error");
      assert.notProperty(write.new_data, "node");
      assert.notProperty(write.new_data, "scheduled_at");
      assert.notProperty(write.new_data, "started_at");
      assert.notProperty(write.new_data, "status");
    });

    it("sends no claim", () => {
      create(notify, values([["reason", Type.bitstring("x")]]));

      assert.notProperty(Batches.current().writes[0], "claim");
    });

    it("answers the job as it now stands", () => {
      const job = Type.tupleGet(
        create(notify, values([["reason", Type.bitstring("x")]])),
        1,
      );

      assert.deepStrictEqual(field(job, "reason"), Type.bitstring("x"));
      assert.match(Bitstring.toText(field(job, "id")), /^[0-9A-Za-z]{22}$/);
    });

    it("answers the job of a signed-in user stamped with that user", () => {
      LocalDatabase.actorEntityId = USER_ID;

      const job = Type.tupleGet(
        create(notify, values([["reason", Type.bitstring("x")]])),
        1,
      );

      assert.deepStrictEqual(field(job, "actor_id"), Type.bitstring(USER_ID));
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("user"));
      assert.deepStrictEqual(field(job, "actor"), Model.notIncluded("actor"));
    });

    it("answers a visitor's job with no actor", () => {
      const job = Type.tupleGet(
        create(notify, values([["reason", Type.bitstring("x")]])),
        1,
      );

      assert.deepStrictEqual(field(job, "actor_id"), Type.nil());
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("visitor"));
    });

    it("answers a visitor's job when the app has no user entity type", () => {
      globalThis.Hologram.sync.model[NOTIFY].relationships = {};
      Model.reset();

      LocalDatabase.actorEntityId = USER_ID;

      const job = Type.tupleGet(
        create(notify, values([["reason", Type.bitstring("x")]])),
        1,
      );

      assert.deepStrictEqual(field(job, "actor_id"), Type.nil());
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("visitor"));
      assert.deepStrictEqual(field(job, "actor"), Model.notIncluded("actor"));
    });

    it("answers the same actor as the row it enqueued reads with", () => {
      LocalDatabase.actorEntityId = USER_ID;

      const job = Type.tupleGet(
        create(notify, values([["reason", Type.bitstring("x")]])),
        1,
      );

      const row = LocalDatabase.getRow(
        NOTIFY,
        Bitstring.toText(field(job, "id")),
      );

      assert.strictEqual(row.actor_id, USER_ID);
      assert.strictEqual(row.actor_kind, "user");
    });

    it("leaves the actor out of a signed-in user's write", () => {
      LocalDatabase.actorEntityId = USER_ID;

      create(notify, values([["reason", Type.bitstring("x")]]));

      assert.deepStrictEqual(Batches.current().writes[0].new_data, {
        reason: "x",
      });
    });

    // The arity-one form is the arity-two one with no values, which is all it claims - this job
    // type declares a required attribute, so both answer the same refusal.
    it("takes the arity-one spelling, which is the arity-two one with no values", () => {
      const fromOne = Elixir_Hologram_Job["create/1"](notify);

      Batches.reset();
      Batches.open("jobs");

      assert.deepStrictEqual(fromOne, create(notify, Type.map([])));
    });

    it("raises for the sentinel in an attribute that isn't server-only, and appends nothing", () => {
      assertBoxedError(
        () => create(notify, values([["reason", Model.serverOnly("reason")]])),
        "Hologram.MisuseError",
        ":reason of MyApp.Jobs.Notify holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("answers a refusal from the declarations and appends nothing", () => {
      const result = create(notify, values([["reason", Type.nil()]]));

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("error"));
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    // The server refuses one more thing here that this tier does not check: a job type declaring
    // no allow lines, under an acting user - the server's denial arrives as the batch's rejection
    // instead.
    it("raises for a module that is not a job type", () => {
      assertBoxedError(
        () => create(task, values([["title", Type.bitstring("x")]])),
        "Hologram.MisuseError",
        "MyApp.Task is not a job type - Job.create takes a module defined with use Hologram.Job",
      );
    });

    it("raises for a value that is not a module at all", () => {
      assertBoxedError(
        () => create(Type.bitstring("x"), Type.map([])),
        "Hologram.MisuseError",
        '"x" is not a job type - Job.create takes a module defined with use Hologram.Job',
      );
    });

    it("raises for an unknown option", () => {
      assertBoxedError(
        () =>
          createWithOpts(
            notify,
            Type.map([]),
            opts([["nope", Type.boolean(true)]]),
          ),
        "Hologram.MisuseError",
        "Job.create takes trust: true as its only option, got: [nope: true]",
      );
    });

    it("raises for claiming an operation", () => {
      assertBoxedError(
        () =>
          createWithOpts(
            notify,
            Type.map([]),
            opts([["authorize", Type.atom("update")]]),
          ),
        "Hologram.MisuseError",
        "Job.create takes trust: true as its only option, got: [authorize: :update]",
      );
    });

    // trust is the server's authority on either half, so a job claiming it belongs in server code.
    it("raises for a trust claim, which is not a client's to make", () => {
      assertBoxedError(
        () =>
          createWithOpts(
            notify,
            Type.map([]),
            opts([["trust", Type.boolean(true)]]),
          ),
        "Hologram.MisuseError",
        "trust is the server's authority - a client cannot claim it",
      );
    });

    it("raises for a value of an attribute the framework sets", () => {
      assertBoxedError(
        () => create(notify, values([["status", Type.bitstring("done")]])),
        "Hologram.MisuseError",
        ":status of MyApp.Jobs.Notify is set by the framework - a job is enqueued as queued, and the worker records the rest",
      );
    });

    it("raises when the write takes the batch over its size limit", () => {
      assertBatchLimit(() =>
        create(notify, values([["reason", Type.bitstring("x")]])),
      );
    });

    it("raises in a spawned process", () => {
      assertWriteRefusedInProcess(
        () => create(notify, values([["reason", Type.bitstring("x")]])),
        "create",
      );
    });
  });

  describe("create!/2 and create!/3", () => {
    it("answers the job directly when the write passes", () => {
      const job = createBang(notify, values([["reason", Type.bitstring("x")]]));

      assert.deepStrictEqual(field(job, "reason"), Type.bitstring("x"));
    });

    it("answers the job of a signed-in user stamped with that user", () => {
      LocalDatabase.actorEntityId = USER_ID;

      const job = createBang(notify, values([["reason", Type.bitstring("x")]]));

      assert.deepStrictEqual(field(job, "actor_id"), Type.bitstring(USER_ID));
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("user"));
    });

    it("raises naming the job type and each violated declaration", () => {
      assertBoxedError(
        () => createBang(notify, values([["reason", Type.nil()]])),
        "Hologram.WriteError",
        "cannot create MyApp.Jobs.Notify:\n  * attribute :reason is required",
      );
    });

    it("raises when the write takes the batch over its size limit", () => {
      assertBatchLimit(() =>
        createBang(notify, values([["reason", Type.bitstring("x")]])),
      );
    });

    it("raises in a spawned process", () => {
      assertWriteRefusedInProcess(
        () => createBang(notify, values([["reason", Type.bitstring("x")]])),
        "create",
      );
    });
  });

  describe("framework_field_names/0", () => {
    it("answers the ones only the framework sets, sorted", () => {
      assert.deepStrictEqual(
        Elixir_Hologram_Job["framework_field_names/0"](),
        Type.list([
          Type.atom("actor"),
          Type.atom("actor_id"),
          Type.atom("actor_kind"),
          Type.atom("attempt"),
          Type.atom("ended_at"),
          Type.atom("error"),
          Type.atom("node"),
          Type.atom("scheduled_at"),
          Type.atom("started_at"),
          Type.atom("status"),
        ]),
      );
    });
  });
});
