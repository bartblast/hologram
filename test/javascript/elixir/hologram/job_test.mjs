"use strict";

import {
  assert,
  assertBatchLimit,
  assertBoxedError,
  defineRuntimeGlobals,
  sinon,
} from "../../support/helpers.mjs";

import Batches from "../../../../assets/js/batches.mjs";
import Bitstring from "../../../../assets/js/bitstring.mjs";
import Elixir_Hologram_Job from "../../../../assets/js/elixir/hologram/job.mjs";
import LocalDatabase from "../../../../assets/js/local_database.mjs";
import Model from "../../../../assets/js/model.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Mirrors the create describes of test/elixir/hologram/job_test.exs, as far as this tier goes:
// there is no worker here, so what a job DOES is not among them - only that enqueuing one is an
// ordinary create of its row.
describe("Elixir_Hologram_Job", () => {
  const NOTIFY = "MyApp.Jobs.Notify";
  const TASK = "MyApp.Task";
  const USER = "MyApp.User";
  const USER_ID = "0aGJ5mNcXSwoOBqfO8DkYM";

  const notify = Type.alias(NOTIFY);
  const task = Type.alias(TASK);

  const create = Elixir_Hologram_Job["create/2"];
  const createBang = Elixir_Hologram_Job["create!/2"];
  const createWithOpts = Elixir_Hologram_Job["create/3"];

  const NOW_MS = 1_756_100_000_123;
  const STAMP = NOW_MS * 1024;

  let timers;

  const field = (struct, name) =>
    struct.data[Type.encodeMapKey(Type.atom(name))][1];

  const values = (pairs) =>
    Type.map(pairs.map(([name, value]) => [Type.atom(name), value]));

  const opts = (pairs) =>
    Type.list(
      pairs.map(([name, value]) => Type.tuple([Type.atom(name), value])),
    );

  beforeEach(() => {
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
  });

  describe("create/2 and create/3", () => {
    it("appends an ordinary create of the job's row", () => {
      const result = create(notify, values([["reason", Type.bitstring("x")]]));

      assert.deepStrictEqual(result.data[0], Type.atom("ok"));

      const [write] = Batches.current().writes;

      assert.equal(write.op, "create");
      assert.equal(write.type, NOTIFY);
      assert.equal(write.stamp, STAMP);
      assert.deepStrictEqual(write.data, {reason: "x"});
    });

    it("leaves the framework's own attributes out of the write", () => {
      create(notify, values([["reason", Type.bitstring("x")]]));

      const [write] = Batches.current().writes;

      assert.notProperty(write.data, "actor_id");
      assert.notProperty(write.data, "actor_kind");
      assert.notProperty(write.data, "attempt");
      assert.notProperty(write.data, "ended_at");
      assert.notProperty(write.data, "error");
      assert.notProperty(write.data, "node");
      assert.notProperty(write.data, "scheduled_at");
      assert.notProperty(write.data, "started_at");
      assert.notProperty(write.data, "status");
    });

    it("sends no claim", () => {
      create(notify, values([["reason", Type.bitstring("x")]]));

      assert.notProperty(Batches.current().writes[0], "claim");
    });

    it("answers the job as it now stands", () => {
      const job = create(notify, values([["reason", Type.bitstring("x")]]))
        .data[1];

      assert.deepStrictEqual(field(job, "reason"), Type.bitstring("x"));
      assert.match(Bitstring.toText(field(job, "id")), /^[0-9A-Za-z]{22}$/);
    });

    it("answers the job of a signed-in user stamped with that user", () => {
      LocalDatabase.actorEntityId = USER_ID;

      const job = create(notify, values([["reason", Type.bitstring("x")]]))
        .data[1];

      assert.deepStrictEqual(field(job, "actor_id"), Type.bitstring(USER_ID));
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("user"));
      assert.deepStrictEqual(field(job, "actor"), Model.notIncluded("actor"));
    });

    it("answers a visitor's job with no actor", () => {
      const job = create(notify, values([["reason", Type.bitstring("x")]]))
        .data[1];

      assert.deepStrictEqual(field(job, "actor_id"), Type.nil());
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("visitor"));
    });

    it("answers a visitor's job when the app has no user entity type", () => {
      globalThis.Hologram.sync.model[NOTIFY].relationships = {};
      Model.reset();

      LocalDatabase.actorEntityId = USER_ID;

      const job = create(notify, values([["reason", Type.bitstring("x")]]))
        .data[1];

      assert.deepStrictEqual(field(job, "actor_id"), Type.nil());
      assert.deepStrictEqual(field(job, "actor_kind"), Type.atom("visitor"));
      assert.deepStrictEqual(field(job, "actor"), Model.notIncluded("actor"));
    });

    it("answers the same actor as the row it enqueued reads with", () => {
      LocalDatabase.actorEntityId = USER_ID;

      const job = create(notify, values([["reason", Type.bitstring("x")]]))
        .data[1];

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

      assert.deepStrictEqual(Batches.current().writes[0].data, {reason: "x"});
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

      assert.deepStrictEqual(result.data[0], Type.atom("error"));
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
