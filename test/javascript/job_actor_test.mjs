"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Batches from "../../assets/js/batches.mjs";
import Bitstring from "../../assets/js/bitstring.mjs";
import * as Elixir_Hologram_Auth from "../../assets/js/elixir/hologram/auth.mjs";
import * as Elixir_Hologram_DB from "../../assets/js/elixir/hologram/db.mjs";
import * as Elixir_Hologram_Job from "../../assets/js/elixir/hologram/job.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import * as ManuallyPortedElixirHologramQueryStage from "../../assets/js/elixir/hologram/query/stage.mjs";
import Model from "../../assets/js/model.mjs";
import QueryKernel from "../../assets/js/query_kernel.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// Mirrors test/elixir/hologram/job_actor_test.exs: a job's actor read the ways any relationship is,
// in queries, rules and derived fields, and from the user entity type through an inverse. The model
// is the one the build bakes for that suite's fixtures, trimmed to the keys read here:
// Hologram.Test.Fixtures.Entity.Module14 is MyApp.User, Hologram.Test.Fixtures.Job.Module5 is
// MyApp.Jobs.Own and Module6 MyApp.Jobs.Shared. What isn't mirrored is the refusal of a create,
// which the rules judge on the server only, and what a session's reads leave out, as the client
// holds only the rows its user may read.
describe("Job actors", () => {
  let originalSync;

  const OWN = "MyApp.Jobs.Own";
  const SHARED = "MyApp.Jobs.Shared";
  const USER = "MyApp.User";

  const ALICE = "02wSyz8E9khZO7aC2RayBN";
  const BOB = "02wSyz8E9khZO7aC2RayBO";
  const STRANGER = "02wSyz8E9khZO7aC2RayBP";

  const JOB_1 = "02wSyz8E9khZO7aC2RayBW";
  const JOB_2 = "02wSyz8E9khZO7aC2RayBX";
  const JOB_3 = "02wSyz8E9khZO7aC2RayBY";

  const DELETE_VERDICT = "delete:4c24ec7e1c4d7f0b";
  const READ_VERDICT = "read:e5df9bb170a1ba38";

  const rule = (overrides) => ({
    predicates: [],
    to: null,
    via: null,
    ...overrides,
  });

  const jobEntry = (policy, verdicts) => ({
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
    constraints: {
      ended_at: {optional: true},
      label: {optional: true},
      scheduled_at: {optional: true},
      started_at: {optional: true},
    },
    creatorRoles: [],
    defaults: {
      actor_kind: Type.atom("visitor"),
      attempt: Type.integer(0n),
      status: Type.atom("queued"),
    },
    derived: {
      actor_email: {
        definition: {name: ["actor", "email"]},
        kind: "scalar",
        type: "string",
        values: null,
      },
    },
    enumValues: {
      actor_kind: ["user", "visitor", "server"],
      status: ["queued", "running", "done", "failed", "cancelled"],
    },
    expandedRoles: {},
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
    inverses: {},
    operations: [
      "create",
      "delete",
      "grant_role",
      "read",
      "read_roles",
      "revoke_role",
      "update",
    ],
    policy,
    relationships: {actor: {optional: true, toMany: false, type: USER}},
    roles: [],
    serverOnly: ["error", "node"],
    verdicts,
  });

  const term = (entity, overrides = {}) => ({
    cardinality: "set",
    entity,
    filter: [],
    include: {},
    skip: null,
    sort: [["id", "asc"]],
    take: null,
    ...overrides,
  });

  const idsMatching = (entity, filter) =>
    QueryKernel.run(term(entity, {filter})).map((node) => node.row.id);

  const quantifier = (kind, source, filter = []) => ({
    filter,
    quantifier: kind,
    source,
  });

  const putJob = (type, id, actorId, overrides = {}) =>
    LocalDatabase.putRow(type, {
      actor_id: actorId,
      actor_kind: actorId === null ? "server" : "user",
      attempt: 0,
      id,
      label: null,
      status: "queued",
      ...overrides,
    });

  const putUser = (id, email) => LocalDatabase.putRow(USER, {email, id});

  const boxedJob = (type, id) =>
    Model.box(type, LocalDatabase.getRow(type, id));

  const can = (userId, operation, job) =>
    Type.isTrue(
      Elixir_Hologram_Auth["can?/3"](
        userId === null ? Type.nil() : Type.bitstring(userId),
        Type.atom(operation),
        job,
      ),
    );

  const create = (type) =>
    Type.tupleGet(Elixir_Hologram_Job["create/1"](Type.alias(type)), 1);

  const field = (struct, name) => Type.mapGet(struct, Type.atom(name));

  // A batch belongs to the user it opened for, so each sign-in opens its own.
  const signIn = (userId) => {
    Batches.reset();
    LocalDatabase.actorKey = userId;
    LocalDatabase.actorEntityId = userId;
    Batches.open("jobs");
  };

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        [OWN]: jobEntry(
          {
            create: [rule({predicates: [["actor_id", "==", {actor: true}]]})],
            read: [rule({predicates: [["actor_id", "==", {actor: true}]]})],
          },
          {},
        ),
        [SHARED]: jobEntry(
          {
            create: [
              rule({
                predicates: [[["actor", "email"], "==", "allowed@example.com"]],
              }),
            ],
            delete: [
              rule({
                predicates: [["actor_email", "==", "deletable@example.com"]],
              }),
            ],
            read: [
              rule({
                predicates: [[["actor", "email"], "==", "shared@example.com"]],
              }),
              rule({via: ["read", ["actor"]]}),
            ],
          },
          {
            delete: {reads: [USER], verdict: DELETE_VERDICT},
            read: {reads: [USER], verdict: READ_VERDICT},
          },
        ),
        [USER]: {
          attributes: {
            created_at: "datetime",
            email: "string",
            id: "id",
            password_hash: "string",
            updated_at: "datetime",
          },
          constraints: {},
          creatorRoles: [],
          defaults: {},
          derived: {
            job_count: {
              definition: {
                query: {
                  cardinality: "count",
                  entity: OWN,
                  filter: [],
                  include: {},
                  skip: null,
                  sort: [],
                  source: {chain: ["jobs"], owner: USER},
                  take: null,
                },
              },
              kind: "scalar",
              type: "integer",
              values: null,
            },
          },
          enumValues: {},
          expandedRoles: {},
          frameworkFields: [],
          inverses: {
            jobs: {
              forward: "actor",
              reference: true,
              sort: [],
              toMany: true,
              type: OWN,
            },
          },
          operations: [
            "create",
            "delete",
            "grant_role",
            "read",
            "read_roles",
            "revoke_role",
            "update",
          ],
          policy: {
            read: [rule({predicates: [["id", "==", {actor: true}]]})],
          },
          relationships: {},
          roles: [],
          serverOnly: ["password_hash"],
          verdicts: {},
        },
      },
      syncedTypes: [OWN, SHARED, USER],
      userEntity: USER,
    };

    LocalDatabase.reset();
    Model.reset();
    signIn(null);

    putUser(ALICE, "alice@example.com");
    putUser(BOB, "bob@example.com");
  });

  afterEach(() => {
    Batches.reset();
    LocalDatabase.reset();
    LocalDatabase.actorKey = null;
    LocalDatabase.actorEntityId = null;

    globalThis.Hologram.sync = originalSync;
  });

  describe("an include", () => {
    it("reads the user a job runs as", () => {
      putJob(OWN, JOB_1, ALICE);

      const [node] = QueryKernel.run(term(OWN, {include: {actor: term(USER)}}));

      assert.equal(node.includes.actor.row.email, "alice@example.com");
    });

    it("reads no actor of a job that runs as the server or a visitor", () => {
      putJob(OWN, JOB_1, null);
      putJob(OWN, JOB_2, null, {actor_kind: "visitor"});

      const nodes = QueryKernel.run(term(OWN, {include: {actor: term(USER)}}));

      assert.deepEqual(
        nodes.map((node) => node.includes.actor),
        [null, null],
      );
    });

    it("leaves out an actor the client doesn't hold", () => {
      putJob(SHARED, JOB_1, STRANGER);

      const [node] = QueryKernel.run(
        term(SHARED, {include: {actor: term(USER)}}),
      );

      assert.equal(node.row.actor_id, STRANGER);
      assert.isNull(node.includes.actor);
    });

    it("reads the acting user of an enqueued job before the server has it", () => {
      signIn(ALICE);
      create(OWN);

      const [node] = QueryKernel.run(term(OWN, {include: {actor: term(USER)}}));

      assert.equal(node.includes.actor.row.email, "alice@example.com");
    });

    it("answers the actor boxed as the user entity type", () => {
      putJob(OWN, JOB_1, ALICE);

      const include = ManuallyPortedElixirHologramQueryStage["include/2"];

      const jobs = Elixir_Hologram_DB["read/1"](
        include(Type.alias(OWN), Type.list([Type.atom("actor")])),
      );

      const actor = field(Type.listHead(jobs), "actor");

      assert.deepStrictEqual(field(actor, "__struct__"), Type.alias(USER));
      assert.equal(
        Bitstring.toText(field(actor, "email")),
        "alice@example.com",
      );
    });

    it("reads the jobs a user enqueued through an inverse", () => {
      putJob(OWN, JOB_1, ALICE);
      putJob(OWN, JOB_2, ALICE);
      putJob(OWN, JOB_3, null);

      const nodes = QueryKernel.run(term(USER, {include: {jobs: term(OWN)}}));

      assert.deepEqual(
        nodes.map((node) => [
          node.row.id,
          node.includes.jobs.map((each) => each.row.id),
        ]),
        [
          [ALICE, [JOB_1, JOB_2]],
          [BOB, []],
        ],
      );
    });

    it("reads an enqueued job through an inverse before the server has it", () => {
      signIn(BOB);
      const job = create(OWN);

      const nodes = QueryKernel.run(term(USER, {include: {jobs: term(OWN)}}));

      assert.deepEqual(
        nodes.map((node) => node.includes.jobs.map((each) => each.row.id)),
        [[], [Bitstring.toText(field(job, "id"))]],
      );
    });

    it("reads a job's actor under an inverse", () => {
      putJob(OWN, JOB_1, ALICE);

      const [alice] = QueryKernel.run(
        term(USER, {
          filter: [["id", "==", ALICE]],
          include: {jobs: term(OWN, {include: {actor: term(USER)}})},
        }),
      );

      assert.equal(
        alice.includes.jobs[0].includes.actor.row.email,
        "alice@example.com",
      );
    });
  });

  describe("a filter", () => {
    beforeEach(() => {
      putJob(OWN, JOB_1, ALICE, {label: "a"});
      putJob(OWN, JOB_2, BOB, {label: "b"});
      putJob(OWN, JOB_3, null);
    });

    it("reads the actor's reference", () => {
      assert.deepEqual(idsMatching(OWN, [["actor_id", "==", ALICE]]), [JOB_1]);
    });

    it("reads a missing actor", () => {
      assert.deepEqual(idsMatching(OWN, [["actor_id", "==", null]]), [JOB_3]);
    });

    it("reads an attribute of the actor", () => {
      assert.deepEqual(
        idsMatching(OWN, [[["actor", "email"], "==", "alice@example.com"]]),
        [JOB_1],
      );
    });

    it("reads an attribute of the actor as missing without an actor", () => {
      assert.deepEqual(idsMatching(OWN, [[["actor", "email"], "==", null]]), [
        JOB_3,
      ]);
    });

    it("reads a quantifier over an inverse", () => {
      assert.deepEqual(
        idsMatching(USER, [
          quantifier("any", ["jobs"], [["label", "==", "a"]]),
        ]),
        [ALICE],
      );
    });

    it("reads the actor from a quantifier over an inverse", () => {
      assert.deepEqual(
        idsMatching(USER, [
          quantifier(
            "any",
            ["jobs"],
            [[["actor", "email"], "==", "alice@example.com"]],
          ),
        ]),
        [ALICE],
      );
    });
  });

  describe("a derived field", () => {
    it("reads an attribute of the actor", () => {
      putJob(OWN, JOB_1, ALICE);
      putJob(OWN, JOB_2, BOB);

      assert.deepEqual(
        idsMatching(OWN, [["actor_email", "==", "alice@example.com"]]),
        [JOB_1],
      );

      const [node] = QueryKernel.run(term(OWN, {include: {actor_email: null}}));

      assert.equal(node.includes.actor_email, "alice@example.com");
    });

    it("is missing on a job with no actor", () => {
      putJob(OWN, JOB_1, null);

      const [node] = QueryKernel.run(term(OWN, {include: {actor_email: null}}));

      assert.isNull(node.includes.actor_email);
    });

    it("counts a user's jobs through the inverse, an enqueued one included", () => {
      putJob(OWN, JOB_1, ALICE);
      putJob(OWN, JOB_2, null);

      signIn(ALICE);
      create(OWN);

      const nodes = QueryKernel.run(term(USER, {include: {job_count: null}}));

      assert.deepEqual(
        nodes.map((node) => node.includes.job_count),
        [2, 0],
      );

      assert.deepEqual(idsMatching(USER, [["job_count", ">", 1]]), [ALICE]);
    });
  });

  describe("a rule", () => {
    it("on the actor's reference answers can?", () => {
      putJob(OWN, JOB_1, ALICE);
      const job = boxedJob(OWN, JOB_1);

      assert.isTrue(can(ALICE, "read", job));
      assert.isFalse(can(BOB, "read", job));
      assert.isFalse(can(null, "read", job));
    });

    it("on the actor's reference gives a visitor no job, not even one with no actor", () => {
      putJob(OWN, JOB_1, null);

      assert.isFalse(can(null, "read", boxedJob(OWN, JOB_1)));
    });

    it("on the actor's reference reads the acting user of an enqueued job", () => {
      signIn(ALICE);
      const job = create(OWN);

      assert.isTrue(can(ALICE, "read", job));
      assert.isFalse(can(BOB, "read", job));
    });

    it("on an attribute of the actor answers can?", () => {
      putUser(BOB, "shared@example.com");
      putJob(SHARED, JOB_1, BOB);
      putJob(SHARED, JOB_2, ALICE);
      putJob(SHARED, JOB_3, null);

      assert.isTrue(can(ALICE, "read", boxedJob(SHARED, JOB_1)));
      assert.isFalse(can(BOB, "read", boxedJob(SHARED, JOB_2)));
      assert.isFalse(can(BOB, "read", boxedJob(SHARED, JOB_3)));
    });

    it("on an attribute of an enqueued job's actor answers can?", () => {
      putUser(ALICE, "shared@example.com");
      signIn(ALICE);

      assert.isTrue(can(BOB, "read", create(SHARED)));
    });

    it("on an attribute of an actor the client doesn't hold answers from the verdict", () => {
      signIn(ALICE);

      putJob(SHARED, JOB_1, STRANGER, {$verdicts: {[READ_VERDICT]: true}});
      putJob(SHARED, JOB_2, STRANGER, {$verdicts: {[READ_VERDICT]: false}});

      assert.isTrue(can(ALICE, "read", boxedJob(SHARED, JOB_1)));
      assert.isFalse(can(ALICE, "read", boxedJob(SHARED, JOB_2)));
    });

    it("delegating to the actor grants a read to a user who may read the actor", () => {
      putJob(SHARED, JOB_1, ALICE);
      const job = boxedJob(SHARED, JOB_1);

      assert.isTrue(can(ALICE, "read", job));
      assert.isFalse(can(BOB, "read", job));
      assert.isFalse(can(null, "read", job));
    });

    it("on a derived field over the actor answers can?", () => {
      putUser(BOB, "deletable@example.com");
      putJob(SHARED, JOB_1, BOB);
      putJob(SHARED, JOB_2, ALICE);

      assert.isTrue(can(ALICE, "delete", boxedJob(SHARED, JOB_1)));
      assert.isFalse(can(ALICE, "delete", boxedJob(SHARED, JOB_2)));
    });
  });
});
