"use strict";

import {
  assert,
  assertBatchLimit,
  assertBoxedError,
  assertWriteRefusedInProcess,
  buildCantWaitErrorMsg,
  buildCantWaitHereErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
  runInProcess,
  sinon,
} from "../../support/helpers.mjs";

import Batches from "../../../../assets/js/batches.mjs";
import HologramBoxedError from "../../../../assets/js/errors/boxed_error.mjs";
import Inspector from "../../../../assets/js/inspector.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import Bitstring from "../../../../assets/js/bitstring.mjs";
import Clock from "../../../../assets/js/clock.mjs";
import Config from "../../../../assets/js/config.mjs";
import DataLayer from "../../../../assets/js/data_layer.mjs";
import Deltas from "../../../../assets/js/deltas.mjs";
import Elixir_Hologram_DB from "../../../../assets/js/elixir/hologram/db.mjs";
import Elixir_Hologram_Entity from "../../../../assets/js/elixir/hologram/entity.mjs";
import Elixir_Hologram_Query_Stage, {
  structFromTerm,
} from "../../../../assets/js/elixir/hologram/query/stage.mjs";
import {deriveGrantId} from "../../../../assets/js/elixir/hologram/auth.mjs";
import LocalDatabase from "../../../../assets/js/local_database.mjs";
import Model from "../../../../assets/js/model.mjs";
import PageAnswers from "../../../../assets/js/page_answers.mjs";
import QuerySpelling from "../../../../assets/js/query_spelling.mjs";
import Scheduler from "../../../../assets/js/erts/scheduler.mjs";
import Type from "../../../../assets/js/type.mjs";
import Utils from "../../../../assets/js/utils.mjs";

defineRuntimeGlobals();

// Mirrors what test/elixir/hologram/db_test.exs asks of read/1 and read/2, against the client's
// own database rather than Postgres. The refusals are the server's, word for word.
//
// Client-only: it runs against the client's own database. test/elixir/hologram/db_test.exs covers the server.
describe("Elixir_Hologram_DB", () => {
  let originalStructFromQueryTerm;
  let originalSync;

  const DOC = "MyApp.Doc";
  const ITEM = "MyApp.Item";
  const NOTE = "MyApp.Note";
  const NOTIFY = "MyApp.Jobs.Notify";
  const ROLE_GRANT = "Hologram.Auth.RoleGrant";
  const TAG = "MyApp.Tag";
  const TASK = "MyApp.Task";
  const USER = "MyApp.User";
  const VAULT = "MyApp.Vault";

  const task = Type.alias(TASK);

  const count = Elixir_Hologram_Query_Stage["count/1"];
  const addRelationship = Elixir_Hologram_Query_Stage["add_relationship/3"];
  const deleteRelationship =
    Elixir_Hologram_Query_Stage["delete_relationship/3"];
  const create = Elixir_Hologram_DB["create/1"];
  const rollback = Elixir_Hologram_DB["rollback/1"];
  const transaction = Elixir_Hologram_DB["transaction/2"];
  const createBang = Elixir_Hologram_DB["create!/1"];
  const deleteBang = Elixir_Hologram_DB["delete!/2"];
  const deleteEntityBang = Elixir_Hologram_DB["delete!/1"];
  const updateBang = Elixir_Hologram_DB["update!/1"];
  const updateByIdBang = Elixir_Hologram_DB["update!/3"];
  const decrement = Elixir_Hologram_Query_Stage["decrement/3"];
  const deleteEntity = Elixir_Hologram_DB["delete/1"];
  const deleteById = Elixir_Hologram_DB["delete/2"];
  const increment = Elixir_Hologram_Query_Stage["increment/3"];
  const putAttribute = Elixir_Hologram_Query_Stage["put_attribute/2"];
  const update = Elixir_Hologram_DB["update/1"];
  const updateById = Elixir_Hologram_DB["update/3"];
  const filter = Elixir_Hologram_Query_Stage["filter/2"];
  const include = Elixir_Hologram_Query_Stage["include/2"];
  const sort = Elixir_Hologram_Query_Stage["sort/2"];
  const one = Elixir_Hologram_Query_Stage["one/1"];
  const read = Elixir_Hologram_DB["read/1"];
  const readById = Elixir_Hologram_DB["read/2"];

  const ID_1 = "02wLIRxqmq3AUo6vl2OW37";
  const ID_2 = "02wLIRxqmq3AUo6vl2OW38";
  const TAG_1 = "02wLIRxqmq3AUo6vl2OW3N";
  const TAG_2 = "02wLIRxqmq3AUo6vl2OW3O";

  const entityNotFound = Type.tuple([
    Type.atom("error"),
    Type.atom("entity_not_found"),
  ]);

  const outsideAction = (verb) =>
    `${verb} was called outside an action - a client write happens inside an action, whose writes ship together when it returns`;

  const field = (struct, name) => Type.mapGet(struct, Type.atom(name));

  const predicates = (pairs) =>
    Type.list(
      pairs.map(([name, value]) => Type.tuple([Type.atom(name), value])),
    );

  // Gives the job type a relationship the framework sets, with its reference field.
  const declareActorRelationship = () => {
    const entry = globalThis.Hologram.sync.model[NOTIFY];

    delete entry.attributes.actor_id;

    entry.frameworkFields = ["actor", ...entry.frameworkFields];

    entry.relationships = {
      actor: {optional: true, toMany: false, type: USER},
    };

    Model.reset();
  };

  const row = (id, overrides = {}) => ({
    done: false,
    id,
    title: "Draft copy",
    ...overrides,
  });

  beforeEach(() => {
    originalStructFromQueryTerm = Inspector.structFromQueryTerm;
    Inspector.structFromQueryTerm = structFromTerm;

    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        // A type carrying a server-only attribute, which the WRITE refuses by name rather than
        // validation refusing its value.
        [DOC]: {
          attributes: {
            api_token: "string",
            created_at: "datetime",
            id: "id",
            title: "string",
            updated_at: "datetime",
          },
          constraints: {api_token: {optional: true}},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          operations: [
            "archive",
            "create",
            "delete",
            "grant_role",
            "publish",
            "read",
            "read_roles",
            "revoke_role",
            "update",
          ],
          relationships: {},
          serverOnly: ["api_token"],
        },
        // A counter with a floor, to show a move past it is still sent.
        [ITEM]: {
          attributes: {id: "id", stock: "integer"},
          constraints: {stock: {min: Type.integer(0)}},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        // A type handing its creator a role, which a create writes into its own batch. The
        // resource type is what a grant row spells it by, and part of every grant's derived id.
        [NOTE]: {
          attributes: {id: "id", title: "string"},
          constraints: {},
          creatorRoles: ["owner"],
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        // A job type - the attributes its framework fills are what tells one apart here.
        [NOTIFY]: {
          attributes: {
            actor_id: "id",
            actor_kind: "enum",
            error: "string",
            id: "id",
            reason: "string",
            status: "string",
          },
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [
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
          relationships: {},
          serverOnly: [],
        },
        [ROLE_GRANT]: {
          attributes: {id: "id", role: "string"},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        [TAG]: {
          attributes: {id: "id", name: "string"},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        [TASK]: {
          attributes: {
            created_at: "datetime",
            done: "boolean",
            id: "id",
            title: "string",
            updated_at: "datetime",
          },
          constraints: {},
          defaults: {},
          // A derived field, which an update refuses by name - it has no column.
          derived: {
            tag_count: {
              definition: {value: 0},
              kind: "scalar",
              type: "integer",
              values: null,
            },
          },
          enumValues: {},
          frameworkFields: [],
          operations: [
            "archive",
            "create",
            "delete",
            "grant_role",
            "publish",
            "read",
            "read_roles",
            "revoke_role",
            "update",
          ],
          // A to-many adds no settable field, so the entries a create sends are unchanged by it.
          relationships: {
            tags: {optional: true, toMany: true, type: TAG},
          },
          serverOnly: [],
        },
        [USER]: {
          attributes: {id: "id", name: "string"},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        // A counter the client is never shown, so a move naming it is refused by name the way a
        // put is - which the row alone cannot say, since it carries no column for it at all.
        [VAULT]: {
          attributes: {balance: "integer", id: "id"},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: ["balance"],
        },
      },
    };

    Batches.reset();
    Clock.reset();
    LocalDatabase.actorKey = null;
    LocalDatabase.actorEntityId = null;
    LocalDatabase.reset();
    Model.reset();
  });

  afterEach(() => {
    Batches.reset();

    Inspector.structFromQueryTerm = originalStructFromQueryTerm;
    globalThis.Hologram.sync = originalSync;
  });

  describe("create/1", () => {
    const ACTOR = "02wLIRxqmq3AUo6vl2OW3G";
    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;
    const TIMESTAMP = "2025-08-25T05:33:20.123000Z";

    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(NOW_MS);
      Batches.open("todos");
    });

    // A batch belongs to the user signed in when its action opened it.
    const openAs = (userId) => {
      Batches.discard();
      LocalDatabase.actorKey = userId;
      Batches.open("todos");
    };

    afterEach(() => {
      timers.restore();
    });

    const struct = (entityType, fields) =>
      Model.box(entityType, {id: ID_1, ...fields});

    it("appends one write entry spelling the row the wire carries", () => {
      create(struct(TASK, {done: false, title: "alpha"}));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          entity_id: ID_1,
          entity_type: TASK,
          new_data: {done: false, title: "alpha"},
          op: "create",
          stamp: STAMP,
        },
      ]);
    });

    // The server judges a write by what it does, and refuses one carrying a claim.
    it("sends no claim", () => {
      create(struct(TASK, {done: false, title: "alpha"}));

      assert.notProperty(Batches.current().writes[0], "claim");
    });

    // The server writes these inside the create's own transaction, and both tiers derive a
    // grant's id from the grant itself - so the row appended here and the one the server inserts
    // are one row. They ride the create's batch, so they land together with it or not at all.
    it("appends the grants a creator takes beside the create", () => {
      openAs(ACTOR);
      LocalDatabase.actorEntityId = ACTOR;

      create(struct(NOTE, {title: "alpha"}));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          entity_id: ID_1,
          entity_type: NOTE,
          new_data: {title: "alpha"},
          op: "create",
          stamp: STAMP,
        },
        {
          entity_id: deriveGrantId(ACTOR, NOTE, ID_1, "owner"),
          entity_type: ROLE_GRANT,
          new_data: {
            granted_by_id: ACTOR,
            entity_id: ID_1,
            entity_type: NOTE,
            role: "owner",
            user_id: ACTOR,
          },
          op: "create",
          stamp: STAMP + 1,
        },
      ]);
    });

    it("appends the links recorded on the entity after the create, in code point order", () => {
      const lower = "02y1zRviSAYGVwSyzxs4qa";
      const upper = "02y1zRviSAYGVwSyzxs4qA";

      const entity = [lower, upper].reduce(
        (linked, id) =>
          addRelationship(linked, Type.atom("tags"), Type.bitstring(id)),
        struct(TASK, {done: false, title: "alpha"}),
      );

      create(
        deleteRelationship(entity, Type.atom("tags"), Type.bitstring(TAG_1)),
      );

      const link = (targetId) => ({
        entity_id: ID_1,
        entity_type: TASK,
        op: "add_relationship",
        relationship: "tags",
        same_call: true,
        stamp: STAMP,
        target_id: targetId,
      });

      assert.deepStrictEqual(Batches.current().writes, [
        {
          entity_id: ID_1,
          entity_type: TASK,
          new_data: {done: false, title: "alpha"},
          op: "create",
          stamp: STAMP,
        },
        link(upper),
        link(lower),
      ]);
    });

    it("appends the links before the grants a creator takes", () => {
      globalThis.Hologram.sync.model[NOTE].relationships = {
        tags: {optional: true, toMany: true, type: TAG},
      };

      Model.reset();

      openAs(ACTOR);
      LocalDatabase.actorEntityId = ACTOR;

      create(
        addRelationship(
          struct(NOTE, {title: "alpha"}),
          Type.atom("tags"),
          Type.bitstring(TAG_1),
        ),
      );

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => [
          write.op,
          write.entity_type,
          write.same_call,
        ]),
        [
          ["create", NOTE, undefined],
          ["add_relationship", NOTE, true],
          ["create", ROLE_GRANT, undefined],
        ],
      );
    });

    it("raises for a link whose target isn't an entity id, and appends nothing", () => {
      const entity = addRelationship(
        struct(TASK, {done: false, title: "alpha"}),
        Type.atom("tags"),
        Type.bitstring("nope"),
      );

      assertBoxedError(
        () => create(entity),
        "Hologram.MisuseError",
        'invalid id "nope" - entity ids are strings of 22 base62 characters',
      );

      assert.deepStrictEqual(Batches.current().writes, []);
      assert.equal(Clock.last(), 0);
    });

    it("skips a recorded delete whose target isn't an entity id", () => {
      const entity = addRelationship(
        struct(TASK, {done: false, title: "alpha"}),
        Type.atom("tags"),
        Type.bitstring(TAG_1),
      );

      create(
        deleteRelationship(entity, Type.atom("tags"), Type.bitstring("nope")),
      );

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => [write.op, write.target_id]),
        [
          ["create", undefined],
          ["add_relationship", TAG_1],
        ],
      );
    });

    it("shows the links in a read on the next line, and answers a row with none recorded", () => {
      LocalDatabase.putRow(TAG, {id: TAG_1, name: "urgent"});
      LocalDatabase.putRow(TAG, {id: TAG_2, name: "later"});

      const result = create(
        addRelationship(
          struct(TASK, {done: false, title: "alpha"}),
          Type.atom("tags"),
          Type.bitstring(TAG_1),
        ),
      );

      const metadata = field(Type.tupleGet(result, 1), "__meta__");

      assert.deepStrictEqual(field(metadata, "relationship_ops"), Type.map([]));

      const stored = Type.listHead(read(include(task, Type.atom("tags"))));

      assert.deepStrictEqual(
        Array.from(Type.listItems(field(stored, "tags")), (tag) =>
          field(tag, "id"),
        ),
        [Type.bitstring(TAG_1)],
      );
    });

    // creator_grants/1's nil clause, mirrored: a row made by nobody grants nobody anything.
    it("appends no grant with nobody signed in", () => {
      create(struct(NOTE, {title: "alpha"}));

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_type),
        [NOTE],
      );
    });

    // The server takes a user id no user entity can have as no data-layer user, and grants it
    // nothing - creator_grants/1's nil clause again.
    it("appends no grant for a user id no user entity can have", () => {
      openAs(7);
      LocalDatabase.actorEntityId = null;

      create(struct(NOTE, {title: "alpha"}));

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_type),
        [NOTE],
      );
    });

    it("appends no grant for a type whose creator takes none", () => {
      openAs(ACTOR);
      LocalDatabase.actorEntityId = ACTOR;

      create(struct(TASK, {done: false, title: "alpha"}));

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_type),
        [TASK],
      );
    });

    // grant_role/3's own idempotency, read off the same derived id: a grant the client holds is
    // not written a second time.
    it("appends no grant the client already holds", () => {
      openAs(ACTOR);
      LocalDatabase.actorEntityId = ACTOR;

      LocalDatabase.putRow(ROLE_GRANT, {
        id: deriveGrantId(ACTOR, NOTE, ID_1, "owner"),
        entity_id: ID_1,
        entity_type: NOTE,
        role: "owner",
        user_id: ACTOR,
      });

      create(struct(NOTE, {title: "alpha"}));

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_type),
        [NOTE],
      );
    });

    it("answers the row as it now stands", () => {
      const result = create(struct(TASK, {done: false, title: "alpha"}));

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));

      const stored = Type.tupleGet(result, 1);

      assert.deepStrictEqual(field(stored, "title"), Type.bitstring("alpha"));

      assert.deepStrictEqual(
        field(stored, "created_at"),
        Model.boxValue(TIMESTAMP, "datetime"),
      );

      assert.deepStrictEqual(
        field(stored, "updated_at"),
        field(stored, "created_at"),
      );
    });

    it("tells apart the times of two rows made within one millisecond", () => {
      create(struct(TASK, {done: false, title: "alpha"}));

      const result = create(
        struct(TASK, {done: false, id: ID_2, title: "beta"}),
      );

      assert.deepStrictEqual(
        field(Type.tupleGet(result, 1), "created_at"),
        Model.boxValue("2025-08-25T05:33:20.123001Z", "datetime"),
      );
    });

    // The server stamps its pair when the row reaches it, so a browser's create has none yet.
    it("answers a row with no server times", () => {
      const result = create(struct(TASK, {done: false, title: "alpha"}));
      const stored = Type.tupleGet(result, 1);

      assert.deepStrictEqual(field(stored, "server_created_at"), Type.nil());
      assert.deepStrictEqual(field(stored, "server_updated_at"), Type.nil());
    });

    it("answers a row whose every settable field takes the write's stamp", () => {
      const result = create(struct(TASK, {done: false, title: "alpha"}));
      const metadata = field(Type.tupleGet(result, 1), "__meta__");

      assert.deepStrictEqual(
        field(metadata, "revisions"),
        Type.map([
          [Type.atom("done"), Type.integer(STAMP)],
          [Type.atom("title"), Type.integer(STAMP)],
        ]),
      );
    });

    it("answers a row carrying nothing of what it was asked to do", () => {
      const created = create(struct(TASK, {done: false, title: "alpha"}));
      const metadata = field(Type.tupleGet(created, 1), "__meta__");

      assert.deepStrictEqual(field(metadata, "claim"), Type.nil());
      assert.deepStrictEqual(field(metadata, "attribute_ops"), Type.map([]));
      assert.deepStrictEqual(field(metadata, "stamp"), Type.nil());
    });

    it("answers a refusal from the declarations and appends nothing", () => {
      const result = create(struct(TASK, {done: false, title: Type.nil()}));

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("error"));
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    // Model.box renders a server-only attribute as the sentinel whatever the row holds, so the
    // value a browser must not write has to be put on the struct the way app code would - by
    // constructing it, which is what Entity.new does and what a form would hand the verb.
    const withServerOnlyValue = () => {
      const held = struct(DOC, {title: "x"});

      return Type.mapPut(
        held,
        Type.atom("api_token"),
        Type.bitstring("secret"),
      );
    };

    it("raises for an id that isn't an entity id, and appends nothing", () => {
      const entity = Model.box(TASK, {
        done: false,
        id: "NOT-AN-ID",
        title: "alpha",
      });

      assertBoxedError(
        () => create(entity),
        "Hologram.MisuseError",
        'invalid id "NOT-AN-ID" - entity ids are strings of 22 base62 characters',
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("raises for a value the client was never shown", () => {
      assertBoxedError(
        () => create(withServerOnlyValue()),
        "Hologram.MisuseError",
        ":api_token of MyApp.Doc is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("creates a struct built here of a type with a server-only default", () => {
      globalThis.Hologram.sync.model[DOC].defaults = {
        api_token: Type.bitstring("token-default"),
      };

      Model.reset();

      const entity = Elixir_Hologram_Entity["new/2"](
        Type.alias(DOC),
        Type.map([[Type.atom("title"), Type.bitstring("x")]]),
      );

      const result = create(entity);

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));
      assert.deepStrictEqual(Batches.current().writes[0].new_data, {
        title: "x",
      });
    });

    it("raises for the sentinel in an attribute that isn't server-only, and appends nothing", () => {
      const entity = Elixir_Hologram_Entity["new/2"](
        Type.alias(DOC),
        Type.map([[Type.atom("title"), Model.serverOnly("title")]]),
      );

      assertBoxedError(
        () => create(entity),
        "Hologram.MisuseError",
        ":title of MyApp.Doc holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("raises for the sentinel in a reference field", () => {
      globalThis.Hologram.sync.model[DOC].relationships = {
        folder: {toMany: false, type: "MyApp.Folder"},
      };

      Model.reset();

      const entity = Elixir_Hologram_Entity["new/2"](
        Type.alias(DOC),
        Type.map([[Type.atom("folder_id"), Model.serverOnly("folder_id")]]),
      );

      assertBoxedError(
        () => create(entity),
        "Hologram.MisuseError",
        ":folder_id of MyApp.Doc holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );
    });

    it("passes over a server-only attribute the row shows as a sentinel", () => {
      const held = struct(DOC, {title: "x"});

      create(held);

      assert.deepStrictEqual(Batches.current().writes[0].new_data, {
        title: "x",
      });
    });

    it("raises for a role grant", () => {
      assertBoxedError(
        () => create(struct(ROLE_GRANT, {role: "editor"})),
        "Hologram.MisuseError",
        "role grants are written only through grant_role/revoke_role",
      );
    });

    it("raises for a job type", () => {
      assertBoxedError(
        () => create(struct(NOTIFY, {reason: "created"})),
        "Hologram.MisuseError",
        "MyApp.Jobs.Notify is a job type - create it through Job.create/2, which records who enqueued it so the worker can run it as them after the transaction commits",
      );
    });

    it("raises when the value is not an entity struct", () => {
      assertBoxedError(
        () => create(Type.bitstring("x")),
        "Hologram.MisuseError",
        'create takes an entity struct, got: "x"',
      );
    });

    it("prints a query term passed where an entity struct goes", () => {
      const term = filter(task, predicates([["done", Type.boolean(true)]]));

      assertBoxedError(
        () => create(term),
        "Hologram.MisuseError",
        "create takes an entity struct, got: %Hologram.Query{entity: MyApp.Task, filter: [{:done, :==, true}]}",
      );
    });

    // What C7a proves is the ENTRY the batch carries; these prove the same write is readable
    // through the database's own getters the moment it is made, which is the seam the whole
    // issue turns on. No production code stands between them - the batch is in the overlay from
    // the moment the action opened it.
    it("puts the row in the database, spelled the way the wire spells one", () => {
      create(struct(TASK, {done: false, title: "Łódź"}));

      assert.deepStrictEqual(LocalDatabase.getRow(TASK, ID_1), {
        created_at: TIMESTAMP,
        done: false,
        id: ID_1,
        server_created_at: null,
        server_created_seq: null,
        server_updated_at: null,
        server_updated_seq: null,
        title: "Łódź",
        title$sort: "lodz",
        updated_at: TIMESTAMP,
        $revisions: {done: STAMP, title: STAMP},
      });
    });

    it("leaves the row the server sent untouched underneath", () => {
      create(struct(TASK, {done: false, title: "alpha"}));

      assert.isNull(LocalDatabase.baseRow(TASK, ID_1));
    });

    it("lists the row through a read on the next line", () => {
      create(struct(TASK, {done: false, title: "alpha"}));

      const result = read(task);

      assert.equal(Type.listLength(result), 1);

      assert.deepStrictEqual(
        field(Type.listHead(result), "title"),
        Type.bitstring("alpha"),
      );
    });

    it("keeps the row once the action's batch is sealed", () => {
      create(struct(TASK, {done: false, title: "alpha"}));
      Batches.close();

      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
    });

    it("takes the row away when the action's writes are discarded", () => {
      create(struct(TASK, {done: false, title: "alpha"}));
      Batches.discard();

      assert.isNull(LocalDatabase.getRow(TASK, ID_1));
      assert.deepStrictEqual(read(task), Type.list([]));
    });

    it("raises when no action is open", () => {
      Batches.reset();

      assertBoxedError(
        () => create(struct(TASK, {done: false, title: "alpha"})),
        "Hologram.MisuseError",
        "create was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
      );
    });
  });

  describe("update/1", () => {
    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;

    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(NOW_MS);
      Batches.open("todos");

      LocalDatabase.putRow(TASK, {
        done: false,
        id: ID_1,
        title: "Draft copy",
        $revisions: {done: 10, title: 11},
      });
    });

    afterEach(() => {
      timers.restore();
    });

    const held = () => Model.box(TASK, LocalDatabase.getRow(TASK, ID_1));

    const pairs = (values) =>
      Type.list(
        values.map(([name, value]) => Type.tuple([Type.atom(name), value])),
      );

    it("appends one entry for the values it puts", () => {
      update(
        putAttribute(held(), pairs([["title", Type.bitstring("Ship it")]])),
      );

      assert.deepStrictEqual(Batches.current().writes, [
        {
          base_revisions: {title: 11},
          entity_id: ID_1,
          entity_type: TASK,
          new_data: {title: "Ship it"},
          op: "update",
          stamp: STAMP,
        },
      ]);
    });

    it("says it was based on the revisions it saw, for the fields it sets", () => {
      update(
        putAttribute(
          held(),
          pairs([
            ["done", Type.boolean(true)],
            ["title", Type.bitstring("x")],
          ]),
        ),
      );

      assert.deepStrictEqual(Batches.current().writes[0].base_revisions, {
        done: 10,
        title: 11,
      });
    });

    it("says it was based on nothing for a field named like an inherited property", () => {
      const entry = globalThis.Hologram.sync.model[TASK];

      entry.attributes.constructor = "string";
      entry.constraints = {...entry.constraints, constructor: {optional: true}};
      Model.reset();

      update(
        putAttribute(held(), pairs([["constructor", Type.bitstring("x")]])),
      );

      assert.deepStrictEqual(Batches.current().writes[0].base_revisions, {});
    });

    it("answers {:ok, entity} with the row as a read now shows it", () => {
      const result = update(
        putAttribute(held(), pairs([["title", Type.bitstring("x")]])),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));

      const entity = Type.tupleGet(result, 1);

      assert.deepStrictEqual(entity, held());
      assert.deepStrictEqual(field(entity, "title"), Type.bitstring("x"));
      assert.deepStrictEqual(field(entity, "done"), Type.boolean(false));

      const metadata = field(entity, "__meta__");

      assert.deepStrictEqual(field(metadata, "attribute_ops"), Type.map([]));
      assert.deepStrictEqual(field(metadata, "relationship_ops"), Type.map([]));

      assert.deepStrictEqual(field(entity, "tags"), Model.notIncluded("tags"));

      assert.deepStrictEqual(
        field(entity, "tag_count"),
        Model.notIncluded("tag_count"),
      );
    });

    it("answers an entity with no relationship loaded, though the struct it was given had one", () => {
      const given = Type.mapPut(held(), Type.atom("tags"), Type.list([]));

      const result = update(
        putAttribute(given, pairs([["title", Type.bitstring("x")]])),
      );

      assert.deepStrictEqual(
        field(Type.tupleGet(result, 1), "tags"),
        Model.notIncluded("tags"),
      );
    });

    it("raises for an edge whose target isn't an entity id, and appends nothing", () => {
      const entity = addRelationship(
        held(),
        Type.atom("tags"),
        Type.bitstring("nope"),
      );

      assertBoxedError(
        () => update(entity),
        "Hologram.MisuseError",
        'invalid id "nope" - entity ids are strings of 22 base62 characters',
      );

      assert.deepStrictEqual(Batches.current().writes, []);
      assert.equal(Clock.last(), 0);
    });

    it("carries no attribute_ops key for an update that only puts", () => {
      update(putAttribute(held(), pairs([["title", Type.bitstring("x")]])));

      assert.notProperty(Batches.current().writes[0], "attribute_ops");
    });

    it("appends the edges it records, in one order", () => {
      const entity = addRelationship(
        addRelationship(held(), Type.atom("tags"), Type.bitstring(TAG_2)),
        Type.atom("tags"),
        Type.bitstring(TAG_1),
      );

      update(entity);

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => [write.op, write.target_id]),
        [
          ["add_relationship", TAG_1],
          ["add_relationship", TAG_2],
        ],
      );
    });

    it("gives every edge of a call that changes only edges the call's one stamp", () => {
      LocalDatabase.replaceFacts(TASK, "tags", ID_1, [TAG_2]);

      update(
        deleteRelationship(
          addRelationship(held(), Type.atom("tags"), Type.bitstring(TAG_1)),
          Type.atom("tags"),
          Type.bitstring(TAG_2),
        ),
      );

      assert.deepStrictEqual(Batches.current().writes, [
        {
          entity_id: ID_1,
          entity_type: TASK,
          op: "add_relationship",
          relationship: "tags",
          stamp: STAMP,
          target_id: TAG_1,
        },
        {
          entity_id: ID_1,
          entity_type: TASK,
          op: "delete_relationship",
          relationship: "tags",
          same_call: true,
          stamp: STAMP,
          target_id: TAG_2,
        },
      ]);
    });

    it("gives the values and the edges of a call one stamp, and the next call a later one", () => {
      update(
        addRelationship(
          addRelationship(
            putAttribute(held(), pairs([["title", Type.bitstring("x")]])),
            Type.atom("tags"),
            Type.bitstring(TAG_1),
          ),
          Type.atom("tags"),
          Type.bitstring(TAG_2),
        ),
      );

      update(addRelationship(held(), Type.atom("tags"), Type.bitstring(TAG_1)));

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => [write.op, write.stamp]),
        [
          ["update", STAMP],
          ["add_relationship", STAMP],
          ["add_relationship", STAMP],
          ["add_relationship", STAMP + 1],
        ],
      );
    });

    // A locale's order puts a lowercase letter before its uppercase one, and the server sorts by
    // code point, where uppercase comes first.
    it("orders edges whose ids differ only in letter case by code point", () => {
      const lower = "02y1zRviSAYGVwSyzxs4qa";
      const upper = "02y1zRviSAYGVwSyzxs4qA";

      const entity = addRelationship(
        addRelationship(held(), Type.atom("tags"), Type.bitstring(lower)),
        Type.atom("tags"),
        Type.bitstring(upper),
      );

      update(entity);

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.target_id),
        [upper, lower],
      );
    });

    it("marks every entry after the call's first as coming with it", () => {
      const entity = addRelationship(
        addRelationship(
          putAttribute(held(), pairs([["title", Type.bitstring("x")]])),
          Type.atom("tags"),
          Type.bitstring(TAG_1),
        ),
        Type.atom("tags"),
        Type.bitstring(TAG_2),
      );

      update(entity);

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => [write.op, write.same_call]),
        [
          ["update", undefined],
          ["add_relationship", true],
          ["add_relationship", true],
        ],
      );
    });

    it("marks the edges after the first of a call that changes only edges", () => {
      const entity = addRelationship(
        addRelationship(held(), Type.atom("tags"), Type.bitstring(TAG_1)),
        Type.atom("tags"),
        Type.bitstring(TAG_2),
      );

      update(entity);

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.same_call),
        [undefined, true],
      );
    });

    it("marks nothing on a call that writes one entry", () => {
      update(addRelationship(held(), Type.atom("tags"), Type.bitstring(TAG_1)));

      assert.notProperty(Batches.current().writes[0], "same_call");
    });

    it("leaves the first entry of the next call in the batch unmarked", () => {
      update(
        addRelationship(
          putAttribute(held(), pairs([["title", Type.bitstring("x")]])),
          Type.atom("tags"),
          Type.bitstring(TAG_1),
        ),
      );

      update(putAttribute(held(), pairs([["title", Type.bitstring("y")]])));

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => [write.op, write.same_call]),
        [
          ["update", undefined],
          ["add_relationship", true],
          ["update", undefined],
        ],
      );
    });

    it("sends no claim on any entry", () => {
      const entity = addRelationship(
        putAttribute(held(), pairs([["title", Type.bitstring("x")]])),
        Type.atom("tags"),
        Type.bitstring(TAG_1),
      );

      update(entity);

      const writes = Batches.current().writes;

      assert.deepStrictEqual(
        writes.map((write) => write.op),
        ["update", "add_relationship"],
      );

      for (const write of writes) {
        assert.notProperty(write, "claim");
      }
    });

    it("answers a refusal from the declarations and appends nothing", () => {
      const result = update(
        putAttribute(held(), pairs([["title", Type.nil()]])),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("error"));
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("appends one entry carrying only the amounts it moves", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 3,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      update(increment(item, Type.atom("stock"), Type.integer(2)));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          attribute_ops: {stock: {increment: 2}},
          entity_id: ID_2,
          entity_type: ITEM,
          op: "update",
          stamp: STAMP,
        },
      ]);
    });

    it("records a move past what a Number holds exactly as a BigInt", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 3,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      update(
        increment(item, Type.atom("stock"), Type.integer(9007199254740993n)),
      );

      assert.strictEqual(
        Batches.current().writes[0].attribute_ops.stock.increment,
        9007199254740993n,
      );
    });

    it("writes a big integer exactly", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 3,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      update(
        putAttribute(
          item,
          Type.list([
            Type.tuple([Type.atom("stock"), Type.integer(9007199254740995n)]),
          ]),
        ),
      );

      assert.strictEqual(
        Batches.current().writes[0].new_data.stock,
        9007199254740995n,
      );
    });

    describe("an amount no column holds, beside another refusal", () => {
      const typeError = (type) =>
        Type.list([Type.tuple([Type.atom("type"), Type.atom(type)])]);

      const heldItem = () => {
        const entry = globalThis.Hologram.sync.model[ITEM];

        entry.attributes = {
          ...entry.attributes,
          note: "string",
          views: "integer",
        };
        Model.reset();

        LocalDatabase.putRow(ITEM, {
          id: ID_2,
          note: null,
          stock: 3,
          views: 0,
          $revisions: {note: 12, stock: 12, views: 12},
        });

        return Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));
      };

      it("answers for a refused put too, as the server does", () => {
        const result = update(
          increment(
            putAttribute(
              heldItem(),
              Type.list([Type.tuple([Type.atom("note"), Type.integer(1)])]),
            ),
            Type.atom("stock"),
            Type.integer(10000000000000000000n),
          ),
        );

        assert.deepStrictEqual(
          result,
          Type.tuple([
            Type.atom("error"),
            Type.map([
              [Type.atom("note"), typeError("string")],
              [Type.atom("stock"), typeError("integer")],
            ]),
          ]),
        );
      });

      it("doesn't judge where another counter lands, as the server doesn't", () => {
        const result = update(
          increment(
            decrement(heldItem(), Type.atom("stock"), Type.integer(5)),
            Type.atom("views"),
            Type.integer(10000000000000000000n),
          ),
        );

        assert.deepStrictEqual(
          result,
          Type.tuple([
            Type.atom("error"),
            Type.map([[Type.atom("views"), typeError("integer")]]),
          ]),
        );
      });
    });

    it("refuses a move by an amount no column holds, even where it would land inside one", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: -5000000000000000000n,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      const result = update(
        increment(
          item,
          Type.atom("stock"),
          Type.integer(10000000000000000000n),
        ),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("stock"),
              Type.list([
                Type.tuple([Type.atom("type"), Type.atom("integer")]),
              ]),
            ],
          ]),
        ]),
      );

      assert.isUndefined(Batches.current()?.writes[0]);
    });

    // An increment is never merged, so there is nothing for it to be based on - and the entry says
    // so by carrying neither new_data nor base_revisions.
    it("says a move was based on nothing", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 3,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      update(increment(item, Type.atom("stock"), Type.integer(2)));

      assert.notProperty(Batches.current().writes[0], "base_revisions");
      assert.notProperty(Batches.current().writes[0], "new_data");
    });

    // The value held here can be out of date, so where a move lands is the server's to judge.
    it("sends a move the held value would take past a declared bound", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 0,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      const result = update(
        decrement(item, Type.atom("stock"), Type.integer(1)),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));
      assert.deepStrictEqual(
        field(Type.tupleGet(result, 1), "stock"),
        Type.integer(-1),
      );
      assert.deepStrictEqual(Batches.current().writes[0].attribute_ops, {
        stock: {increment: -1},
      });
      assert.strictEqual(LocalDatabase.getRow(ITEM, ID_2).stock, -1);
    });

    it("sends a move the held value would take past what a column holds", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 9223372036854775807n,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      const result = update(
        increment(item, Type.atom("stock"), Type.integer(1)),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));
      assert.deepStrictEqual(Batches.current().writes[0].attribute_ops, {
        stock: {increment: 1},
      });

      assert.strictEqual(
        LocalDatabase.getRow(ITEM, ID_2).stock,
        9223372036854775808n,
      );
    });

    it("doesn't raise from update!/1 for a move the held value would take past a bound", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 0,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      const result = updateBang(
        decrement(item, Type.atom("stock"), Type.integer(1)),
      );

      assert.deepStrictEqual(field(result, "stock"), Type.integer(-1));
      assert.deepStrictEqual(Batches.current().writes[0].attribute_ops, {
        stock: {increment: -1},
      });
    });

    // What the entries carry is asserted above; these read the same write back through the
    // database, which is what an action does on its next line.
    it("shows the value it put, at the revision it set", () => {
      update(
        putAttribute(held(), pairs([["title", Type.bitstring("Ship it")]])),
      );

      const row = LocalDatabase.getRow(TASK, ID_1);

      assert.equal(row.title, "Ship it");
      assert.equal(row.title$sort, "ship it");
      assert.deepStrictEqual(row.$revisions, {done: 10, title: STAMP});
    });

    it("leaves the row the server sent untouched underneath", () => {
      update(
        putAttribute(held(), pairs([["title", Type.bitstring("Ship it")]])),
      );

      assert.equal(LocalDatabase.baseRow(TASK, ID_1).title, "Draft copy");
      assert.equal(LocalDatabase.baseRow(TASK, ID_1).$revisions.title, 11);
    });

    it("shows a moved counter moved, its revision left alone", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 3,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      update(increment(item, Type.atom("stock"), Type.integer(2)));

      const row = LocalDatabase.getRow(ITEM, ID_2);

      assert.equal(row.stock, 5);
      assert.equal(row.$revisions.stock, 12);
    });

    // The chain D1 rests on: a second write to a column says it was based on what the FIRST one
    // stored, because the first one wrote its stamp into the row this one read. Nothing is
    // predicted - base_revisions is simply what the local row holds.
    it("bases a second write to a column on the stamp the first one set", () => {
      update(putAttribute(held(), pairs([["title", Type.bitstring("First")]])));
      update(
        putAttribute(held(), pairs([["title", Type.bitstring("Second")]])),
      );

      const [first, second] = Batches.current().writes;

      assert.deepStrictEqual(first.base_revisions, {title: 11});
      assert.deepStrictEqual(second.base_revisions, {title: first.stamp});
      assert.equal(LocalDatabase.getRow(TASK, ID_1).title, "Second");
    });

    describe("the previous target of a to-one reference", () => {
      const BOARD_1 = "02wLIRxqmq3AUo6vl2OW3H";
      const BOARD_2 = "02wLIRxqmq3AUo6vl2OW3I";
      const OWNER_1 = "02wLIRxqmq3AUo6vl2OW3J";

      beforeEach(() => {
        Object.assign(globalThis.Hologram.sync.model[TASK].relationships, {
          board: {optional: true, toMany: false, type: "MyApp.Board"},
          owner: {optional: true, toMany: false, type: "MyApp.User"},
        });

        Model.reset();

        LocalDatabase.putRow(TASK, {
          board_id: BOARD_1,
          done: false,
          id: ID_1,
          owner_id: null,
          title: "Draft copy",
          $revisions: {board_id: 10, done: 10, title: 11},
        });
      });

      const put = (values) => update(putAttribute(held(), pairs(values)));

      const oldData = () =>
        Batches.current().writes.map((write) => write.old_data);

      it("sends it for a reference the update sets", () => {
        put([["board_id", Type.bitstring(BOARD_2)]]);

        assert.deepStrictEqual(Batches.current().writes, [
          {
            base_revisions: {board_id: 10},
            entity_id: ID_1,
            entity_type: TASK,
            new_data: {board_id: BOARD_2},
            old_data: {board_id: BOARD_1},
            op: "update",
            stamp: STAMP,
          },
        ]);
      });

      it("sends it for a reference the update clears", () => {
        put([["board_id", Type.nil()]]);

        assert.deepStrictEqual(oldData(), [{board_id: BOARD_1}]);
      });

      it("sends null for a reference that was unset", () => {
        put([["owner_id", Type.bitstring(OWNER_1)]]);

        assert.deepStrictEqual(oldData(), [{owner_id: null}]);
      });

      it("sends only the references the update sets", () => {
        put([
          ["board_id", Type.bitstring(BOARD_2)],
          ["owner_id", Type.bitstring(OWNER_1)],
          ["title", Type.bitstring("Ship it")],
        ]);

        assert.deepStrictEqual(oldData(), [
          {board_id: BOARD_1, owner_id: null},
        ]);
      });

      it("sends none when the update sets no reference", () => {
        put([["title", Type.bitstring("Ship it")]]);

        assert.notProperty(Batches.current().writes[0], "old_data");
      });

      it("sends none for a reference the held row has no value for", () => {
        LocalDatabase.putRow(TASK, {done: false, id: ID_1, title: "x"});

        // Only the row under the struct lacks the field, the struct reads it as nil.
        put([["board_id", Type.bitstring(BOARD_2)]]);

        assert.notProperty(Batches.current().writes[0], "old_data");
      });

      it("sends what an earlier update of the action set", () => {
        put([["board_id", Type.bitstring(BOARD_2)]]);
        put([["board_id", Type.nil()]]);
        put([["board_id", Type.bitstring(BOARD_1)]]);

        assert.deepStrictEqual(oldData(), [
          {board_id: BOARD_1},
          {board_id: BOARD_2},
          {board_id: null},
        ]);
      });

      it("sends what an unsent update of an earlier action set", () => {
        const earlier = Batches.current();

        put([["board_id", Type.bitstring(BOARD_2)]]);
        earlier.seal(1);
        Batches.open("todos");
        put([["board_id", Type.nil()]]);

        assert.deepStrictEqual(oldData(), [{board_id: BOARD_2}]);
      });

      it("sends what the held row has, not what the struct was read with", () => {
        const stale = held();

        put([["board_id", Type.bitstring(BOARD_2)]]);
        update(putAttribute(stale, pairs([["board_id", Type.nil()]])));

        assert.deepStrictEqual(oldData(), [
          {board_id: BOARD_1},
          {board_id: BOARD_2},
        ]);
      });

      it("sends it once for a call that changes an edge too", () => {
        const entity = addRelationship(
          held(),
          Type.atom("tags"),
          Type.bitstring(TAG_1),
        );

        update(
          putAttribute(entity, pairs([["board_id", Type.bitstring(BOARD_2)]])),
        );

        assert.deepStrictEqual(oldData(), [{board_id: BOARD_1}, undefined]);
      });

      it("sends it for an update by id", () => {
        updateById(
          task,
          Type.bitstring(ID_1),
          Type.map([[Type.atom("board_id"), Type.bitstring(BOARD_2)]]),
        );

        assert.deepStrictEqual(oldData(), [{board_id: BOARD_1}]);
      });

      it("sends null for a row the action created without it", () => {
        const created = Model.box(TASK, {
          board_id: null,
          done: false,
          id: ID_2,
          owner_id: null,
          title: "New",
        });

        create(created);

        update(
          putAttribute(
            Model.box(TASK, LocalDatabase.getRow(TASK, ID_2)),
            pairs([["board_id", Type.bitstring(BOARD_1)]]),
          ),
        );

        assert.deepStrictEqual(oldData(), [undefined, {board_id: null}]);
      });

      it("sends none with a delete", () => {
        deleteEntity(held());

        assert.notProperty(Batches.current().writes[0], "old_data");
      });
    });

    it("shows the edges it recorded", () => {
      update(addRelationship(held(), Type.atom("tags"), Type.bitstring(TAG_1)));

      assert.deepStrictEqual(
        LocalDatabase.getTargetIds(TASK, "tags", ID_1),
        new Set([TAG_1]),
      );
    });

    it("takes the change away when the action's writes are discarded", () => {
      update(
        putAttribute(held(), pairs([["title", Type.bitstring("Ship it")]])),
      );

      Batches.discard();

      assert.equal(LocalDatabase.getRow(TASK, ID_1).title, "Draft copy");
    });

    it("raises when the struct records no change", () => {
      assertBoxedError(
        () => update(held()),
        "Hologram.MisuseError",
        "update takes recorded changes - put values with put_attribute, move counters with increment or decrement, and edges with add_relationship or delete_relationship. A field set directly on the struct is not recorded: writing the whole struct would overwrite concurrent changes to fields you didn't touch.",
      );
    });

    it("prints a query term passed where an entity struct goes", () => {
      const term = filter(task, predicates([["done", Type.boolean(true)]]));

      assertBoxedError(
        () => update(term),
        "Hologram.MisuseError",
        "update takes an entity struct, got: %Hologram.Query{entity: MyApp.Task, filter: [{:done, :==, true}]}",
      );
    });

    it("raises for an id that isn't a canonical UUID", () => {
      const invalid = Model.box(TASK, {
        done: false,
        id: "constructor",
        title: "x",
      });

      assertBoxedError(
        () =>
          update(
            putAttribute(invalid, pairs([["title", Type.bitstring("y")]])),
          ),
        "Hologram.MisuseError",
        'invalid id "constructor" - entity ids are strings of 22 base62 characters',
      );
    });

    it("answers {:error, :entity_not_found} for a row this client does not hold, and appends nothing", () => {
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});

      assert.deepStrictEqual(
        update(putAttribute(absent, pairs([["title", Type.bitstring("y")]]))),
        entityNotFound,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    // A type sync never sends has no row this client will ever hold, so the answer would never
    // change.
    it("refuses a row this client does not hold, of a type sync never sends", () => {
      globalThis.Hologram.sync.syncedTypes = [];
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});

      assertBoxedError(
        () =>
          update(putAttribute(absent, pairs([["title", Type.bitstring("y")]]))),
        "Hologram.MisuseError",
        `cannot update ${TASK} - browser code never names it, so sync never sends its rows - name the entity type as written in browser code, or update it in a command`,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("answers {:error, :entity_not_found} for a row this client does not hold, of a type sync sends", () => {
      globalThis.Hologram.sync.syncedTypes = [TASK];
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});

      assert.deepStrictEqual(
        update(putAttribute(absent, pairs([["title", Type.bitstring("y")]]))),
        entityNotFound,
      );
    });

    it("updates a held row of a type sync never sends", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      const result = update(
        putAttribute(held(), pairs([["title", Type.bitstring("y")]])),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));
    });

    it("raises the batch error outside an action, for a row this client does not hold", () => {
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});
      Batches.reset();

      assertBoxedError(
        () =>
          update(putAttribute(absent, pairs([["title", Type.bitstring("y")]]))),
        "Hologram.MisuseError",
        outsideAction("update"),
      );
    });

    it("raises for a put of an attribute the framework sets on a job, and appends nothing", () => {
      const job = Model.box(NOTIFY, {id: ID_2, status: "queued"});

      assertBoxedError(
        () =>
          update(
            putAttribute(job, pairs([["status", Type.bitstring("done")]])),
          ),
        "Hologram.MisuseError",
        ":status of MyApp.Jobs.Notify is set by the framework - an update can't change it",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("raises for a put of the reference of a relationship the framework sets", () => {
      declareActorRelationship();

      const job = Model.box(NOTIFY, {id: ID_2, status: "queued"});

      assertBoxedError(
        () =>
          update(
            putAttribute(job, pairs([["actor_id", Type.bitstring(ID_1)]])),
          ),
        "Hologram.MisuseError",
        ":actor_id of MyApp.Jobs.Notify is set by the framework - an update can't change it",
      );
    });

    // The stage refuses the sentinel, so only a struct carrying a real number reaches the verb -
    // which is what Entity.new and a form both hand it.
    it("raises for a move naming a counter the client was never shown", () => {
      LocalDatabase.putRow(VAULT, {id: ID_2});

      const vault = Type.mapPut(
        Model.box(VAULT, LocalDatabase.getRow(VAULT, ID_2)),
        Type.atom("balance"),
        Type.integer(7),
      );

      assertBoxedError(
        () => update(increment(vault, Type.atom("balance"), Type.integer(1))),
        "Hologram.MisuseError",
        ":balance of MyApp.Vault is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("raises for a put of the sentinel, and appends nothing", () => {
      const entity = putAttribute(
        held(),
        pairs([["title", Model.serverOnly("title")]]),
      );

      assertBoxedError(
        () => update(entity),
        "Hologram.MisuseError",
        ":title of MyApp.Task holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("updates another field of a row showing a sentinel", () => {
      LocalDatabase.putRow(DOC, {id: ID_2, title: "x"});

      const doc = Model.box(DOC, LocalDatabase.getRow(DOC, ID_2));

      assert.deepStrictEqual(
        Type.tupleGet(
          update(putAttribute(doc, pairs([["title", Type.bitstring("y")]]))),
          0,
        ),
        Type.atom("ok"),
      );
    });

    it("raises for a put of the sentinel to a reference field", () => {
      globalThis.Hologram.sync.model[TASK].relationships = {
        folder: {toMany: false, type: "MyApp.Folder"},
      };

      Model.reset();

      const entity = putAttribute(
        held(),
        pairs([["folder_id", Model.serverOnly("folder_id")]]),
      );

      assertBoxedError(
        () => update(entity),
        "Hologram.MisuseError",
        ":folder_id of MyApp.Task holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );
    });

    it("raises for a put naming a value the client was never shown", () => {
      LocalDatabase.putRow(DOC, {id: ID_2, title: "x"});

      const doc = Model.box(DOC, LocalDatabase.getRow(DOC, ID_2));

      assertBoxedError(
        () =>
          update(
            putAttribute(doc, pairs([["api_token", Type.bitstring("s")]])),
          ),
        "Hologram.MisuseError",
        ":api_token of MyApp.Doc is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("raises for a put naming a value the client was never shown, on a row it doesn't hold", () => {
      const doc = Model.box(DOC, {id: ID_2, title: "x"});

      assertBoxedError(
        () =>
          update(
            putAttribute(doc, pairs([["api_token", Type.bitstring("s")]])),
          ),
        "Hologram.MisuseError",
        ":api_token of MyApp.Doc is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("raises when no action is open", () => {
      const entity = putAttribute(
        held(),
        pairs([["title", Type.bitstring("x")]]),
      );

      Batches.reset();

      assertBoxedError(
        () => update(entity),
        "Hologram.MisuseError",
        "update was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
      );
    });
  });

  // What the browser refuses by itself is what the values a call states can't pass, whatever the
  // server holds. Everything else goes to the server, which judges every write.
  describe("update/1 of rules reading the row after the change", () => {
    const ACTOR = "02wLIRxqmq3AUo6vl2OW3G";
    const BOARD = "MyApp.Board";
    const BOARD_1 = "02wLIRxqmq3AUo6vl2OW3H";
    const BOARD_2 = "02wLIRxqmq3AUo6vl2OW3I";
    const CARD = "MyApp.Card";
    const LABEL = "MyApp.Label";
    const LABEL_1 = "02wLIRxqmq3AUo6vl2OW3J";

    const rule = (overrides = {}) => ({
      predicates: [],
      to: null,
      via: null,
      ...overrides,
    });

    const newName = (name) => ({name, outer: 1});

    const datetimeInYear = (year, utcOffset = 0n) =>
      Type.struct("DateTime", [
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(1)],
        [Type.atom("hour"), Type.integer(0)],
        [
          Type.atom("microsecond"),
          Type.tuple([Type.integer(0), Type.integer(6)]),
        ],
        [Type.atom("minute"), Type.integer(0)],
        [Type.atom("month"), Type.integer(1)],
        [Type.atom("second"), Type.integer(0)],
        [Type.atom("std_offset"), Type.integer(0)],
        [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
        [Type.atom("utc_offset"), Type.integer(utcOffset)],
        [Type.atom("year"), Type.integer(year)],
        [Type.atom("zone_abbr"), Type.bitstring("UTC")],
      ]);

    const dateInYear = (year) =>
      Type.struct("Date", [
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(1)],
        [Type.atom("month"), Type.integer(1)],
        [Type.atom("year"), Type.integer(year)],
      ]);

    const exact = (predicates, overrides = {}) =>
      rule({new: {predicates}, ...overrides});

    const newIs = (name, value) => exact([[newName(name), "==", value]]);

    const ok = Type.atom("ok");

    let timers;

    const defineCard = (policy) => {
      const plain = (attributes) => ({
        attributes,
        constraints: {},
        defaults: {},
        enumValues: {},
        frameworkFields: [],
        inverses: {},
        policy: {},
        relationships: {},
        serverOnly: [],
      });

      globalThis.Hologram.sync.model[BOARD] = plain({
        archived: "boolean",
        id: "id",
      });

      globalThis.Hologram.sync.model[LABEL] = plain({id: "id"});

      globalThis.Hologram.sync.model[CARD] = {
        ...plain({
          count: "integer",
          id: "id",
          code: "string",
          held_at: "datetime",
          held_on: "date",
          note: "string",
          rating: "float",
          status: "enum",
          title: "string",
        }),
        constraints: {
          code: {
            format: {
              opts: Type.list([]),
              parsed: [
                0,
                [
                  [8, 0],
                  [2, 1, null, 0, [5, "s", 1]],
                  [8, 1],
                ],
              ],
              source: "^\\S+$",
            },
            optional: true,
          },
          held_at: {optional: true},
          held_on: {optional: true},
          note: {optional: true},
          rating: {optional: true},
          title: {optional: true},
        },
        enumValues: {status: ["pending", "approved", "rejected"]},
        policy,
        relationships: {
          board: {optional: true, toMany: false, type: BOARD},
          labels: {toMany: true, type: LABEL},
        },
      };

      Model.reset();

      LocalDatabase.putRow(CARD, {
        board_id: BOARD_1,
        count: 9,
        id: ID_1,
        note: "a",
        status: "pending",
        title: "t",
      });

      LocalDatabase.putRow(BOARD, {archived: false, id: BOARD_1});
      LocalDatabase.putRow(BOARD, {archived: false, id: BOARD_2});
    };

    const card = () => Model.box(CARD, LocalDatabase.getRow(CARD, ID_1));

    const put = (values) =>
      putAttribute(
        card(),
        Type.list(
          Object.entries(values).map(([name, value]) =>
            Type.tuple([Type.atom(name), value]),
          ),
        ),
      );

    const status = (label) => ({status: Type.atom(label)});
    const note = (text) => ({note: Type.bitstring(text)});

    const denied = (fields, hint = "") =>
      `not allowed to update ${CARD} "${ID_1}" - no allow line that holds covers ${fields}${hint}`;

    const assertDenied = (values, fields, hint) =>
      assertBoxedError(
        () => update(put(values)),
        "Hologram.AccessDeniedError",
        denied(fields, hint),
      );

    const assertSent = (entity) => {
      assert.deepStrictEqual(Type.tupleGet(update(entity), 0), ok);
      assert.equal(Batches.current().writes.length, 1);
    };

    beforeEach(() => {
      timers = sinon.useFakeTimers(1_756_100_000_123);
      Batches.open("todos");
      LocalDatabase.actorEntityId = ACTOR;
    });

    afterEach(() => {
      timers.restore();
      LocalDatabase.actorEntityId = null;
    });

    describe("what the call alone decides", () => {
      it("sends a value its rule allows", () => {
        defineCard({"update:status": [newIs("status", "approved")]});

        assertSent(put(status("approved")));
      });

      it("refuses a value its rule can't allow", () => {
        defineCard({"update:status": [newIs("status", "approved")]});

        assertDenied(status("rejected"), ":status");
        assert.equal(Batches.current().writes.length, 0);
      });

      it("judges update/3 the same way", () => {
        defineCard({"update:status": [newIs("status", "approved")]});

        assertBoxedError(
          () =>
            updateById(
              Type.alias(CARD),
              Type.bitstring(ID_1),
              Type.map([[Type.atom("status"), Type.atom("rejected")]]),
            ),
          "Hologram.AccessDeniedError",
          denied(":status"),
        );
      });

      it("refuses whatever the stored row holds, when the stated value fails", () => {
        defineCard({
          "update:status": [
            exact([
              ["status", "==", "pending"],
              [newName("status"), "==", "approved"],
            ]),
          ],
        });

        assertDenied(status("rejected"), ":status");
      });

      it("refuses a rule with a role when its stated value fails", () => {
        defineCard({
          "update:status": [
            exact([[newName("status"), "==", "approved"]], {
              to: [["own", ["editor"]]],
            }),
          ],
        });

        assertDenied(status("rejected"), ":status");
      });

      it("compares two stated values", () => {
        defineCard({
          "update:note": [
            exact([[newName("note"), "==", {attribute: newName("title")}]]),
          ],
          "update:title": [rule()],
        });

        assertDenied(
          {note: Type.bitstring("x"), title: Type.bitstring("y")},
          ":note",
        );
      });

      it("reads a list of allowed values", () => {
        defineCard({
          "update:status": [
            exact([[newName("status"), "in", ["approved", "pending"]]]),
          ],
        });

        assertDenied(status("rejected"), ":status");
      });

      it("orders an enum by its declared values", () => {
        defineCard({
          "update:status": [exact([[newName("status"), ">", "pending"]])],
        });

        assertDenied(status("pending"), ":status");

        assert.deepStrictEqual(
          Type.tupleGet(update(put(status("approved"))), 0),
          Type.atom("ok"),
        );
      });

      it("refuses when every alternative of a disjunction fails", () => {
        defineCard({
          "update:status": [
            exact([
              {
                or: [
                  [[newName("status"), "==", "approved"]],
                  [[newName("status"), "==", "pending"]],
                ],
              },
            ]),
          ],
        });

        assertDenied(status("rejected"), ":status");
      });

      it("judges an integer past 2^53 by its exact value", () => {
        defineCard({
          "update:count": [
            exact([[newName("count"), "==", {$integer: "9007199254740993"}]]),
          ],
        });

        assertDenied({count: Type.integer(9007199254740995n)}, ":count");
        assertSent(put({count: Type.integer(9007199254740993n)}));
      });

      it("judges a whole float past 2^64 by its value", () => {
        defineCard({
          "update:rating": [
            exact([[newName("rating"), "!=", 6.853704104479601e19]]),
          ],
        });

        assertDenied({rating: Type.float(6.853704104479601e19)}, ":rating");
        assertSent(put({rating: Type.float(6.8537041044796015e19)}));
      });

      it("sends a change another line allows", () => {
        defineCard({
          "update:status": [
            newIs("status", "approved"),
            newIs("status", "rejected"),
          ],
        });

        assertSent(put(status("rejected")));
      });

      it("reads a stated empty reference", () => {
        defineCard({
          "update:board": [exact([[newName("board_id"), "!=", null]])],
        });

        assertDenied({board_id: Type.nil()}, ":board");
      });

      it("refuses a changed field no line covers", () => {
        defineCard({"update:status": [newIs("status", "approved")]});

        assertDenied({...status("approved"), ...note("x")}, ":note");
      });

      it("names every refused field, sorted", () => {
        defineCard({
          "update:note": [newIs("note", "x")],
          "update:status": [newIs("status", "approved")],
        });

        assertDenied({...status("rejected"), ...note("y")}, ":note, :status");
      });

      describe("a counter moved beside a value the rule refuses", () => {
        const INVALID_COUNT =
          " (the value given for :count is invalid, so its rule read the stored value)";

        const moved = (amount) => () =>
          update(
            increment(
              put(note("no")),
              Type.atom("count"),
              Type.integer(amount),
            ),
          );

        beforeEach(() => {
          defineCard({update: [newIs("note", "ok")]});
        });

        it("refuses it with the value it names as refused", () => {
          assertBoxedError(
            moved(1n),
            "Hologram.AccessDeniedError",
            denied(":count, :note"),
          );
        });

        it("says a move past what the column holds was invalid", () => {
          assertBoxedError(
            moved(9_223_372_036_854_775_807n),
            "Hologram.AccessDeniedError",
            denied(":count, :note", INVALID_COUNT),
          );
        });

        it("says an amount no column holds was invalid", () => {
          assertBoxedError(
            moved(10_000_000_000_000_000_000n),
            "Hologram.AccessDeniedError",
            denied(":count, :note", INVALID_COUNT),
          );
        });

        // A move carrying a float, which only a hand-edited struct can.
        const withFloatAmount = (entity) => {
          const meta = field(entity, "__meta__");
          const ops = field(meta, "attribute_ops");
          const floatOp = Type.tuple([Type.atom("increment"), Type.float(1.5)]);

          return Type.mapPut(
            entity,
            Type.atom("__meta__"),
            Type.mapPut(
              meta,
              Type.atom("attribute_ops"),
              Type.mapPut(ops, Type.atom("count"), floatOp),
            ),
          );
        };

        it("answers an amount that isn't an integer with its violation", () => {
          defineCard({update: [rule()]});

          const entity = increment(card(), Type.atom("count"), Type.integer(1));

          assert.deepStrictEqual(
            update(withFloatAmount(entity)),
            Type.tuple([
              Type.atom("error"),
              Type.map([
                [
                  Type.atom("count"),
                  Type.list([
                    Type.tuple([Type.atom("type"), Type.atom("integer")]),
                  ]),
                ],
              ]),
            ]),
          );
        });

        it("says an amount that isn't an integer was invalid when it refuses", () => {
          const entity = increment(
            put(note("no")),
            Type.atom("count"),
            Type.integer(1),
          );

          assertBoxedError(
            () => update(withFloatAmount(entity)),
            "Hologram.AccessDeniedError",
            denied(":count, :note", INVALID_COUNT),
          );
        });

        it("refuses it when this client holds no value for the counter", () => {
          const entity = increment(
            put(note("no")),
            Type.atom("count"),
            Type.integer(1),
          );

          LocalDatabase.putRow(CARD, {
            ...LocalDatabase.getRow(CARD, ID_1),
            count: null,
          });

          assertBoxedError(
            () => update(entity),
            "Hologram.AccessDeniedError",
            denied(":count, :note"),
          );
        });

        it("refuses it ahead of another field's invalid value", () => {
          assertBoxedError(
            () =>
              update(
                increment(
                  put({...note("no"), ...status("bogus")}),
                  Type.atom("count"),
                  Type.integer(1),
                ),
              ),
            "Hologram.AccessDeniedError",
            denied(
              ":count, :note, :status",
              " (the value given for :status is invalid, so its rule read the stored value)",
            ),
          );
        });
      });

      it("says a refused field's value was invalid", () => {
        defineCard({"update:status": [newIs("note", "x")]});

        assertDenied(
          {...note("y"), ...status("bogus")},
          ":note, :status",
          " (the value given for :status is invalid, so its rule read the stored value)",
        );
      });
    });

    describe("what only the server can decide", () => {
      it("leaves a type with no new() rule alone", () => {
        defineCard({
          "update:status": [rule({predicates: [["status", "==", "approved"]]})],
        });

        assertSent(put(status("rejected")));
      });

      it("leaves a condition on the stored value", () => {
        defineCard({
          "update:status": [
            exact([
              ["status", "==", "rejected"],
              [newName("status"), "==", "approved"],
            ]),
          ],
        });

        assertSent(put(status("approved")));
      });

      it("leaves a counter, whatever the held value makes it", () => {
        defineCard({
          "update:count": [exact([[newName("count"), "<=", 10]])],
        });

        assertSent(increment(card(), Type.atom("count"), Type.integer(5)));
      });

      it("leaves a name the call doesn't state", () => {
        defineCard({
          "update:note": [exact([[newName("title"), "==", "other"]])],
        });

        assertSent(put(note("x")));
      });

      it("leaves a role", () => {
        defineCard({
          "update:board": [exact([{hasRole: [["board"], BOARD, ["member"]]}])],
        });

        assertSent(put({board_id: Type.bitstring(BOARD_2)}));
      });

      it("leaves a role line for a visitor", () => {
        LocalDatabase.actorEntityId = null;

        defineCard({
          "update:status": [
            exact([[newName("status"), "==", "approved"]], {
              to: [["own", ["editor"]]],
            }),
          ],
        });

        assertSent(put(status("approved")));
      });

      it("leaves a delegation", () => {
        defineCard({
          "update:board": [exact([{can: ["read", ["board"]]}])],
        });

        assertSent(put({board_id: Type.bitstring(BOARD_2)}));
      });

      it("leaves a path through a related row", () => {
        defineCard({
          "update:board": [
            exact([[newName(["board", "archived"]), "==", true]]),
          ],
        });

        assertSent(put({board_id: Type.bitstring(BOARD_2)}));
      });

      it("leaves a reference to a row, which may not exist", () => {
        defineCard({
          "update:board": [exact([[newName("board_id"), "==", null]])],
        });

        assertSent(put({board_id: Type.bitstring(BOARD_2)}));
      });

      it("leaves a condition on the acting user", () => {
        defineCard({
          "update:note": [exact([[newName("note"), "==", {actor: true}]])],
        });

        assertSent(put(note("x")));
      });

      it("leaves a quantifier", () => {
        defineCard({
          "update:labels": [
            exact([
              {
                filter: [],
                quantifier: "none",
                source: {name: ["labels"], outer: 1},
              },
            ]),
          ],
        });

        LocalDatabase.putRow(LABEL, {id: LABEL_1});
        LocalDatabase.addFact(CARD, "labels", ID_1, LABEL_1);

        assertSent(
          addRelationship(card(), Type.atom("labels"), Type.bitstring(ID_2)),
        );
      });

      it("leaves a rule's clause the build sends as a marker", () => {
        defineCard({"update:status": [exact([{server: true}])]});

        assertSent(put(status("rejected")));
      });

      it("leaves a disjunction with an open alternative", () => {
        defineCard({
          "update:status": [
            exact([
              {
                or: [
                  [[newName("status"), "==", "approved"]],
                  [["title", "==", "t"]],
                ],
              },
            ]),
          ],
        });

        assertSent(put(status("rejected")));
      });

      it("leaves a value with a format, which the two regex engines can judge differently", () => {
        defineCard({"update:code": [newIs("code", "x")]});

        assertSent(put({code: Type.bitstring("ab")}));
      });

      it("leaves a refused field with a format, whose hint it can't be sure of", () => {
        defineCard({
          "update:code": [newIs("note", "x")],
          "update:note": [rule()],
        });

        assertSent(put({code: Type.bitstring("ab"), ...note("y")}));
      });

      it("leaves a date past what a JavaScript date holds", () => {
        defineCard({
          "update:held_on": [exact([[newName("held_on"), "==", "2026-01-01"]])],
        });

        assertSent(put({held_on: dateInYear(280000)}));
      });

      it("refuses a datetime whose offset moves it past what the database holds, as the server does", () => {
        defineCard({
          "update:held_at": [
            exact([[newName("held_at"), ">=", "2026-01-01T00:00:00.000000Z"]]),
          ],
        });

        assert.deepStrictEqual(
          update(put({held_at: datetimeInYear(2026, -10_000_000_000_000n)})),
          Type.tuple([
            Type.atom("error"),
            Type.map([
              [
                Type.atom("held_at"),
                Type.list([
                  Type.tuple([Type.atom("type"), Type.atom("datetime")]),
                ]),
              ],
            ]),
          ]),
        );

        assert.isUndefined(Batches.current()?.writes[0]);
      });

      it("doesn't refuse a field holding a far date, which a bound can't judge", () => {
        defineCard({
          "update:held_at": [newIs("note", "x")],
          "update:note": [rule()],
        });

        globalThis.Hologram.sync.model[CARD].constraints.held_at = {
          min: datetimeInYear(2000),
          optional: true,
        };

        Model.reset();

        const result = update(
          put({held_at: datetimeInYear(300000), ...note("y")}),
        );

        assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("error"));
      });

      it("leaves a write with an open field beside a refused one", () => {
        defineCard({
          "update:note": [exact([{server: true}])],
          "update:status": [newIs("status", "approved")],
        });

        assertSent(put({...status("rejected"), ...note("y")}));
      });

      it("answers an invalid value with its violations when its rule is open", () => {
        defineCard({"update:status": [newIs("status", "approved")]});

        const result = update(put(status("bogus")));

        assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("error"));
        assert.equal(Batches.current().writes.length, 0);
      });
    });
  });

  describe("update/3", () => {
    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;

    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(NOW_MS);
      Batches.open("todos");

      LocalDatabase.putRow(TASK, {
        done: false,
        id: ID_1,
        title: "Draft copy",
        $revisions: {done: 10, title: 11},
      });
    });

    afterEach(() => {
      timers.restore();
    });

    const changes = (values) =>
      Type.map(values.map(([name, value]) => [Type.atom(name), value]));

    it("raises for the sentinel, and appends nothing", () => {
      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_1),
            changes([["title", Model.serverOnly("title")]]),
          ),
        "Hologram.MisuseError",
        ":title of MyApp.Task holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("writes the changes it was given", () => {
      const result = updateById(
        task,
        Type.bitstring(ID_1),
        changes([["title", Type.bitstring("Ship it")]]),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("ok"));

      assert.deepStrictEqual(
        Type.tupleGet(result, 1),
        Model.box(TASK, LocalDatabase.getRow(TASK, ID_1)),
      );

      assert.deepStrictEqual(
        field(Type.tupleGet(result, 1), "title"),
        Type.bitstring("Ship it"),
      );

      assert.deepStrictEqual(Batches.current().writes, [
        {
          base_revisions: {title: 11},
          entity_id: ID_1,
          entity_type: TASK,
          new_data: {title: "Ship it"},
          op: "update",
          stamp: STAMP,
        },
      ]);
    });

    it("shows the change through the database", () => {
      updateById(
        task,
        Type.bitstring(ID_1),
        changes([["title", Type.bitstring("Ship it")]]),
      );

      assert.equal(LocalDatabase.getRow(TASK, ID_1).title, "Ship it");
    });

    describe("changes the server would refuse", () => {
      const invalid = (listed) =>
        `invalid changes for ${TASK} - only declared attributes and to-one relationships can be updated: ${listed}`;

      const pair = (name, value) => Type.tuple([name, value]);
      const nope = Type.atom("nope");

      const update = (given, id = ID_1) =>
        updateById(task, Type.bitstring(id), given);

      it("names a repeated unknown name once", () => {
        assertBoxedError(
          () =>
            update(
              Type.list([
                pair(nope, Type.integer(1)),
                pair(nope, Type.integer(2)),
              ]),
            ),
          "Hologram.MisuseError",
          invalid(":nope"),
        );
      });

      it("names 0.0 and -0.0 as two names", () => {
        assertBoxedError(
          () =>
            update(
              Type.list([
                pair(Type.float(0.0), Type.integer(1)),
                pair(Type.float(-0.0), Type.integer(2)),
              ]),
            ),
          "Hologram.MisuseError",
          invalid("-0.0, 0.0"),
        );
      });

      it("takes the last value of a repeated name", () => {
        const title = Type.atom("title");

        update(
          Type.list([
            pair(title, Type.bitstring("first")),
            pair(title, Type.bitstring("last")),
          ]),
        );

        assert.deepStrictEqual(Batches.current().writes[0].new_data, {
          title: "last",
        });
      });

      it("refuses an improper list as Map.new/1 does", () => {
        const improper = Type.improperList([
          pair(nope, Type.integer(1)),
          pair(Type.atom("other"), Type.integer(2)),
        ]);

        assertBoxedError(
          () => update(improper),
          "ArgumentError",
          "errors were found at the given arguments:\n\n  * 1st argument: not a proper list\n",
        );
      });

      it("refuses a list holding something other than a pair as Map.new/1 does", () => {
        assertBoxedError(
          () => update(Type.list([Type.integer(1)])),
          "ArgumentError",
          "argument error",
        );
      });

      it("reads a pair list whose key isn't an atom", () => {
        assertBoxedError(
          () => update(Type.list([pair(Type.bitstring("x"), Type.integer(1))])),
          "Hologram.MisuseError",
          invalid('"x"'),
        );
      });

      it("names every refused key in the order of its printed text", () => {
        assertBoxedError(
          () =>
            update(
              Type.map([
                [Type.map([]), Type.integer(1)],
                [nope, Type.integer(2)],
                [Type.bitstring("x"), Type.integer(3)],
                [Type.integer(7), Type.integer(4)],
                [Type.tuple([Type.atom("t")]), Type.integer(5)],
                [Type.list([Type.integer(1)]), Type.integer(6)],
              ]),
            ),
          "Hologram.MisuseError",
          invalid('"x", %{}, 7, :nope, [1], {:t}'),
        );
      });

      it("orders keys equal as numbers by their printed text", () => {
        assertBoxedError(
          () =>
            update(
              Type.map([
                [Type.float(1.0), Type.atom("a")],
                [Type.integer(1), Type.atom("b")],
              ]),
            ),
          "Hologram.MisuseError",
          invalid("1, 1.0"),
        );
      });

      it("orders keys whatever their values are", () => {
        const port = Type.port("nonode@nohost", [0, 11]);

        assertBoxedError(
          () =>
            update(
              Type.list([
                pair(Type.atom("a"), Type.integer(1)),
                pair(Type.integer(0), Type.integer(2)),
                pair(Type.integer(1), port),
                pair(Type.float(1.0), port),
              ]),
            ),
          "Hologram.MisuseError",
          invalid("0, 1, 1.0, :a"),
        );
      });

      it("answers {:error, :entity_not_found} for a bad value on a missing row with nobody signed in", () => {
        assert.deepStrictEqual(
          update(changes([["title", Type.integer(1)]]), ID_2),
          entityNotFound,
        );
      });

      it("answers {:error, :entity_not_found} for a bad value on a missing row for a signed-in user", () => {
        LocalDatabase.actorEntityId = ID_1;

        try {
          assert.deepStrictEqual(
            update(changes([["title", Type.integer(1)]]), ID_2),
            entityNotFound,
          );
        } finally {
          LocalDatabase.actorEntityId = null;
        }
      });

      it("reads an enumerable that isn't a list or a plain map", () => {
        const original = globalThis.Elixir_Enum;

        globalThis.Elixir_Enum = {
          "to_list/1": () =>
            Type.list([pair(Type.atom("title"), Type.bitstring("Ship it"))]),
        };

        try {
          update(Type.struct("MapSet", [[Type.atom("map"), Type.map([])]]));
        } finally {
          globalThis.Elixir_Enum = original;
        }

        assert.deepStrictEqual(Batches.current().writes[0].new_data, {
          title: "Ship it",
        });
      });

      it("answers no entity for a type the model doesn't carry", () => {
        assertBoxedError(
          () =>
            updateById(
              Type.alias("MyApp.Nothing"),
              Type.bitstring(ID_1),
              Type.map([[nope, Type.integer(1)]]),
            ),
          "Hologram.MisuseError",
          `cannot update MyApp.Nothing - no entity with id "${ID_1}"`,
        );
      });

      it("refuses an id that isn't a canonical UUID", () => {
        assertBoxedError(
          () =>
            update(
              changes([["title", Type.bitstring("Ship it")]]),
              "constructor",
            ),
          "Hologram.MisuseError",
          'invalid id "constructor" - entity ids are strings of 22 base62 characters',
        );
      });

      it("refuses a bitstring id that isn't a binary", () => {
        const id = Type.bitstring([1, 0, 1]);

        assertBoxedError(
          () =>
            updateById(
              task,
              id,
              changes([["title", Type.bitstring("Ship it")]]),
            ),
          "Hologram.MisuseError",
          `invalid id ${Interpreter.inspect(id)} - entity ids are strings of 22 base62 characters`,
        );
      });

      it("prints a map id with its keys sorted", () => {
        const id = Type.map([
          [Type.atom("zeta"), Type.integer(1)],
          [Type.atom("alpha"), Type.integer(2)],
        ]);

        assertBoxedError(
          () =>
            updateById(
              task,
              id,
              changes([["title", Type.bitstring("Ship it")]]),
            ),
          "Hologram.MisuseError",
          "invalid id %{alpha: 2, zeta: 1} - entity ids are strings of 22 base62 characters",
        );
      });

      it("refuses a nil id", () => {
        assertBoxedError(
          () =>
            updateById(
              task,
              Type.nil(),
              changes([["title", Type.bitstring("Ship it")]]),
            ),
          "Hologram.MisuseError",
          "invalid id nil - entity ids are strings of 22 base62 characters",
        );
      });

      it("judges the names before the id", () => {
        assertBoxedError(
          () => update(Type.map([[nope, Type.integer(1)]]), "constructor"),
          "Hologram.MisuseError",
          invalid(":nope"),
        );
      });

      it("reads no entry off the model object's prototype", () => {
        assertBoxedError(
          () =>
            updateById(
              Type.atom("constructor"),
              Type.bitstring(ID_1),
              Type.map([[nope, Type.integer(1)]]),
            ),
          "Hologram.MisuseError",
          `cannot update constructor - no entity with id "${ID_1}"`,
        );
      });

      it("judges the changes before looking up the row", () => {
        assertBoxedError(
          () => update(Type.map([[nope, Type.integer(1)]]), ID_2),
          "Hologram.MisuseError",
          invalid(":nope"),
        );
      });
    });

    it("names the given values in a refusal of update!/3 read as Map.new/1 reads them", () => {
      const original = globalThis.Elixir_Enum;

      globalThis.Elixir_Enum = {
        "to_list/1": () =>
          Type.list([Type.tuple([Type.atom("title"), Type.integer(1)])]),
      };

      try {
        assertBoxedError(
          () =>
            Elixir_Hologram_DB["update!/3"](
              task,
              Type.bitstring(ID_1),
              Type.struct("MapSet", [[Type.atom("map"), Type.map([])]]),
            ),
          "Hologram.WriteError",
          `cannot update ${TASK} "${ID_1}":\n  * attribute :title must be of type :string, got: 1`,
        );
      } finally {
        globalThis.Elixir_Enum = original;
      }
    });

    it("takes a keyword list as well as a map", () => {
      updateById(
        task,
        Type.bitstring(ID_1),
        Type.list([
          Type.tuple([Type.atom("title"), Type.bitstring("Ship it")]),
        ]),
      );

      assert.deepStrictEqual(Batches.current().writes[0].new_data, {
        title: "Ship it",
      });
    });

    it("answers a refusal from the declarations", () => {
      const result = updateById(
        task,
        Type.bitstring(ID_1),
        changes([["title", Type.nil()]]),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("error"));
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("answers {:error, :entity_not_found} for a row this client does not hold, and appends nothing", () => {
      assert.deepStrictEqual(
        updateById(
          task,
          Type.bitstring(ID_2),
          changes([["title", Type.bitstring("x")]]),
        ),
        entityNotFound,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("refuses a row this client does not hold, of a type sync never sends", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_2),
            changes([["title", Type.bitstring("x")]]),
          ),
        "Hologram.MisuseError",
        `cannot update ${TASK} - browser code never names it, so sync never sends its rows - name the entity type as written in browser code, or update it in a command`,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("answers {:error, :entity_not_found} for a row this client does not hold, of a type sync sends", () => {
      globalThis.Hologram.sync.syncedTypes = [TASK];

      assert.deepStrictEqual(
        updateById(
          task,
          Type.bitstring(ID_2),
          changes([["title", Type.bitstring("x")]]),
        ),
        entityNotFound,
      );
    });

    it("raises the batch error outside an action, for a row this client does not hold", () => {
      Batches.reset();

      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_2),
            changes([["title", Type.bitstring("x")]]),
          ),
        "Hologram.MisuseError",
        outsideAction("update"),
      );
    });

    it("raises for a server-only name before it looks for the row", () => {
      assertBoxedError(
        () =>
          updateById(
            Type.alias(DOC),
            Type.bitstring(ID_2),
            changes([["api_token", Type.bitstring("s")]]),
          ),
        "Hologram.MisuseError",
        ":api_token of MyApp.Doc is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("raises for a server-only name outside an action, as update/1 does", () => {
      Batches.reset();

      assertBoxedError(
        () =>
          updateById(
            Type.alias(DOC),
            Type.bitstring(ID_2),
            changes([["api_token", Type.bitstring("s")]]),
          ),
        "Hologram.MisuseError",
        ":api_token of MyApp.Doc is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("raises for the sentinel before it looks for the row", () => {
      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_2),
            changes([["title", Model.serverOnly("title")]]),
          ),
        "Hologram.MisuseError",
        ":title of MyApp.Task holds %Hologram.Entity.ServerOnly{}, not a value - the browser never gets a server-only value, so write a value or leave the field out",
      );
    });

    it("raises when nothing is changed", () => {
      assertBoxedError(
        () => updateById(task, Type.bitstring(ID_1), changes([])),
        "Hologram.MisuseError",
        "invalid changes for MyApp.Task - at least one declared attribute or to-one relationship must be changed",
      );
    });

    it("raises on a change to a derived field", () => {
      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_1),
            changes([["tag_count", Type.integer(3)]]),
          ),
        "Hologram.MisuseError",
        "invalid changes for MyApp.Task - :tag_count is a derived field of MyApp.Task - it's computed from its definition, so it's read-only",
      );
    });

    it("raises for a field the framework sets on a job, before judging the other names", () => {
      assertBoxedError(
        () =>
          updateById(
            Type.alias(NOTIFY),
            Type.bitstring(ID_1),
            changes([
              ["nope", Type.integer(1)],
              ["status", Type.bitstring("done")],
            ]),
          ),
        "Hologram.MisuseError",
        ":status of MyApp.Jobs.Notify is set by the framework - an update can't change it",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    for (const [name, value] of [
      ["actor", Type.nil()],
      ["actor_id", Type.bitstring(ID_1)],
    ]) {
      it(`raises for ${name} of a relationship the framework sets`, () => {
        declareActorRelationship();

        assertBoxedError(
          () =>
            updateById(
              Type.alias(NOTIFY),
              Type.bitstring(ID_1),
              changes([[name, value]]),
            ),
          "Hologram.MisuseError",
          `:${name} of MyApp.Jobs.Notify is set by the framework - an update can't change it`,
        );
      });
    }

    // Every offending name at once, where the struct form refuses the first it meets - and a
    // system attribute is among them, because it is not a settable column.
    it("raises naming every field that cannot be updated", () => {
      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_1),
            changes([
              ["nope", Type.integer(1)],
              ["created_at", Type.nil()],
            ]),
          ),
        "Hologram.MisuseError",
        "invalid changes for MyApp.Task - only declared attributes and to-one relationships can be updated: :created_at, :nope",
      );
    });

    it("raises for a role grant", () => {
      assertBoxedError(
        () =>
          updateById(
            Type.alias(ROLE_GRANT),
            Type.bitstring(ID_1),
            changes([["role", Type.bitstring("editor")]]),
          ),
        "Hologram.MisuseError",
        "role grants are written only through grant_role/revoke_role",
      );
    });
  });

  describe("delete/1 and delete/2", () => {
    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;

    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(NOW_MS);
      Batches.open("todos");

      LocalDatabase.putRow(TASK, {
        done: false,
        id: ID_1,
        title: "Draft copy",
        $revisions: {done: 10, title: 11},
      });

      LocalDatabase.addFact(TASK, "tags", ID_1, TAG_1);
    });

    afterEach(() => {
      timers.restore();
    });

    const held = () => Model.box(TASK, LocalDatabase.getRow(TASK, ID_1));

    // A delete touches every column, so it says it was based on the whole map - the server keeps
    // it only if none of them moved since this client last saw the row.
    it("appends an entry based on the row's whole revision map", () => {
      assert.deepStrictEqual(deleteEntity(held()), Type.atom("ok"));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          base_revisions: {done: 10, title: 11},
          entity_id: ID_1,
          entity_type: TASK,
          op: "delete",
          stamp: STAMP,
        },
      ]);
    });

    // The server refuses a write naming a field the framework sets, so a delete can't say it was
    // based on one.
    it("leaves the fields the framework sets out of a job's revision map", () => {
      declareActorRelationship();

      LocalDatabase.putRow(NOTIFY, {
        actor_id: null,
        actor_kind: "visitor",
        id: ID_2,
        reason: "created",
        status: "done",
        $revisions: {
          actor_id: 10,
          actor_kind: 10,
          attempt: 12,
          ended_at: 13,
          reason: 11,
          scheduled_at: 10,
          started_at: 12,
          status: 13,
        },
      });

      deleteById(Type.alias(NOTIFY), Type.bitstring(ID_2));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          base_revisions: {reason: 11},
          entity_id: ID_2,
          entity_type: NOTIFY,
          op: "delete",
          stamp: STAMP,
        },
      ]);
    });

    it("answers alike whether given a struct or a type and an id", () => {
      deleteEntity(held());

      const fromStruct = Batches.current().writes[0];

      Batches.discard();
      Batches.open("todos");
      deleteById(task, Type.bitstring(ID_1));

      assert.deepStrictEqual(Batches.current().writes[0], {
        ...fromStruct,
        stamp: Batches.current().writes[0].stamp,
      });
    });

    it("sends no claim", () => {
      deleteEntity(held());

      assert.notProperty(Batches.current().writes[0], "claim");
    });

    it("takes the row and its outgoing edges out of the database", () => {
      deleteById(task, Type.bitstring(ID_1));

      assert.isNull(LocalDatabase.getRow(TASK, ID_1));
      assert.deepStrictEqual(read(task), Type.list([]));

      assert.deepStrictEqual(
        LocalDatabase.getTargetIds(TASK, "tags", ID_1),
        new Set(),
      );
    });

    it("leaves the row the server sent untouched underneath", () => {
      deleteById(task, Type.bitstring(ID_1));

      assert.isNotNull(LocalDatabase.baseRow(TASK, ID_1));
    });

    it("puts the row back when the action's writes are discarded", () => {
      deleteById(task, Type.bitstring(ID_1));
      Batches.discard();

      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
    });

    // The server answers :ok for a row that is not there, and that answer does not carry - here
    // "absent" also covers a row never synced and a row this user may not see, so answering :ok
    // would silently drop a delete of a row alive on the server.
    it("answers {:error, :entity_not_found} for a row this client does not hold, and appends nothing", () => {
      assert.deepStrictEqual(
        deleteById(task, Type.bitstring(ID_2)),
        entityNotFound,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("answers {:error, :entity_not_found} for a struct whose row this client does not hold", () => {
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});

      assert.deepStrictEqual(deleteEntity(absent), entityNotFound);
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("refuses a row this client does not hold, of a type sync never sends", () => {
      globalThis.Hologram.sync.syncedTypes = [];
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});
      const message = `cannot delete ${TASK} - browser code never names it, so sync never sends its rows - name the entity type as written in browser code, or delete it in a command`;

      assertBoxedError(
        () => deleteById(task, Type.bitstring(ID_2)),
        "Hologram.MisuseError",
        message,
      );

      assertBoxedError(
        () => deleteEntity(absent),
        "Hologram.MisuseError",
        message,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("answers {:error, :entity_not_found} for a row this client does not hold, of a type sync sends", () => {
      globalThis.Hologram.sync.syncedTypes = [TASK];

      assert.deepStrictEqual(
        deleteById(task, Type.bitstring(ID_2)),
        entityNotFound,
      );
    });

    it("deletes a held row of a type sync never sends", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      assert.deepStrictEqual(
        deleteById(task, Type.bitstring(ID_1)),
        Type.atom("ok"),
      );
    });

    it("answers {:error, :entity_not_found} for a row deleted earlier in the action", () => {
      deleteById(task, Type.bitstring(ID_1));

      assert.deepStrictEqual(
        deleteById(task, Type.bitstring(ID_1)),
        entityNotFound,
      );

      assert.equal(Batches.current().writes.length, 1);
    });

    it("raises for a type the model doesn't carry", () => {
      assertBoxedError(
        () => deleteById(Type.alias("MyApp.Nothing"), Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        `cannot delete MyApp.Nothing - no entity with id "${ID_1}"`,
      );
    });

    it("raises for a malformed id", () => {
      assertBoxedError(
        () => deleteById(task, Type.bitstring("constructor")),
        "Hologram.MisuseError",
        'invalid id "constructor" - entity ids are strings of 22 base62 characters',
      );
    });

    it("raises the batch error outside an action, for a row this client does not hold", () => {
      Batches.reset();

      assertBoxedError(
        () => deleteById(task, Type.bitstring(ID_2)),
        "Hologram.MisuseError",
        outsideAction("delete"),
      );
    });

    it("raises for a role grant", () => {
      assertBoxedError(
        () => deleteById(Type.alias(ROLE_GRANT), Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        "role grants are written only through grant_role/revoke_role",
      );
    });

    it("raises when the value is not an entity struct", () => {
      assertBoxedError(
        () => deleteEntity(Type.bitstring("x")),
        "Hologram.MisuseError",
        'delete takes an entity struct, got: "x"',
      );
    });

    it("prints a query term passed where an entity struct goes", () => {
      const term = filter(task, predicates([["done", Type.boolean(true)]]));

      assertBoxedError(
        () => deleteEntity(term),
        "Hologram.MisuseError",
        "delete takes an entity struct, got: %Hologram.Query{entity: MyApp.Task, filter: [{:done, :==, true}]}",
      );
    });

    it("raises when no action is open", () => {
      Batches.reset();

      assertBoxedError(
        () => deleteById(task, Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        "delete was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
      );
    });
  });

  describe("a delete of a user", () => {
    const REFUSAL =
      "cannot delete MyApp.User - deleting users is not supported yet. To close an account, overwrite its personal fields with DB.update, revoke the roles the user holds with Auth.revoke_role and log out each of their sessions with delete_user_id";

    const user = Type.alias(USER);

    beforeEach(() => {
      globalThis.Hologram.sync.userEntity = USER;
      Batches.open("todos");

      LocalDatabase.putRow(USER, {
        id: ID_1,
        name: "Ann",
        $revisions: {name: 10},
      });
    });

    const held = () => Model.box(USER, LocalDatabase.getRow(USER, ID_1));

    const assertRefused = (fun) => {
      assertBoxedError(fun, "Hologram.MisuseError", REFUSAL);
      assert.deepStrictEqual(Batches.current().writes, []);
      assert.isNotNull(LocalDatabase.getRow(USER, ID_1));
    };

    it("is refused by delete/1", () => {
      assertRefused(() => deleteEntity(held()));
    });

    it("is refused by delete/2", () => {
      assertRefused(() => deleteById(user, Type.bitstring(ID_1)));
    });

    it("is refused by delete!/1", () => {
      assertRefused(() => deleteEntityBang(held()));
    });

    it("is refused by delete!/2", () => {
      assertRefused(() => deleteBang(user, Type.bitstring(ID_1)));
    });

    it("is refused the same way for a row this client does not hold", () => {
      assertRefused(() => deleteById(user, Type.bitstring(ID_2)));
    });

    it("is refused the same way when no action is open", () => {
      Batches.reset();

      assertBoxedError(
        () => deleteById(user, Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        REFUSAL,
      );
    });

    const assertDeleted = () => {
      assert.deepStrictEqual(
        deleteById(user, Type.bitstring(ID_1)),
        Type.atom("ok"),
      );

      assert.strictEqual(Batches.current().writes[0].entity_type, USER);
      assert.isNull(LocalDatabase.getRow(USER, ID_1));
    };

    it("passes for a type that isn't the user entity type", () => {
      globalThis.Hologram.sync.userEntity = NOTE;

      assertDeleted();
    });

    it("passes when the client has no user entity type", () => {
      globalThis.Hologram.sync.userEntity = null;

      assertDeleted();
    });
  });

  describe("transaction/2 and rollback/1", () => {
    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(1_756_100_000_123);
      Batches.open("todos");
    });

    afterEach(() => {
      timers.restore();
    });

    // A zero-arity function as transpiled app code hands one over.
    const fun = (body) =>
      clauseFunFixture(
        0,
        [{params: (_context) => [], guards: [], body}],
        contextFixture(),
      );

    const noOpts = Type.list([]);

    const creating = (title) =>
      create(Model.box(TASK, {done: false, id: ID_1, title}));

    const misuse = (returned) =>
      "DB.transaction/2 takes a function that returns :ok, {:ok, value} or {:error, reason} - " +
      "{:error, reason} rolls the transaction back and the other two commit it. " +
      `The function returned ${returned}`;

    it("answers :ok when the function returns :ok", () => {
      assert.deepStrictEqual(
        transaction(
          fun(() => Type.atom("ok")),
          noOpts,
        ),
        Type.atom("ok"),
      );
    });

    it("answers {:ok, value} when the function returns it", () => {
      assert.deepStrictEqual(
        transaction(
          fun(() => Type.tuple([Type.atom("ok"), Type.atom("done")])),
          noOpts,
        ),
        Type.tuple([Type.atom("ok"), Type.atom("done")]),
      );
    });

    it("keeps the writes made inside it when the function returns :ok", () => {
      transaction(
        fun(() => {
          creating("alpha");

          return Type.atom("ok");
        }),
        noOpts,
      );

      assert.equal(Batches.current().writes.length, 1);
      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
    });

    it("keeps the writes made inside it when the function returns {:ok, value}", () => {
      transaction(
        fun(() => {
          creating("alpha");

          return Type.tuple([Type.atom("ok"), Type.atom("done")]);
        }),
        noOpts,
      );

      assert.equal(Batches.current().writes.length, 1);
      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
    });

    it("answers {:error, reason} when the function returns it", () => {
      assert.deepStrictEqual(
        transaction(
          fun(() => Type.tuple([Type.atom("error"), Type.atom("nope")])),
          noOpts,
        ),
        Type.tuple([Type.atom("error"), Type.atom("nope")]),
      );
    });

    it("takes back the writes when the function returns {:error, reason}", () => {
      creating("before");

      transaction(
        fun(() => {
          create(Model.box(TASK, {done: false, id: ID_2, title: "inside"}));

          return Type.tuple([Type.atom("error"), Type.atom("nope")]);
        }),
        noOpts,
      );

      assert.equal(Batches.current().writes.length, 1);
      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
      assert.isNull(LocalDatabase.getRow(TASK, ID_2));
    });

    it("raises for a function returning anything else, and takes back its writes", () => {
      assertBoxedError(
        () =>
          transaction(
            fun(() => {
              creating("alpha");

              return Type.tuple([
                Type.atom("ok"),
                Type.atom("done"),
                Type.atom("extra"),
              ]);
            }),
            noOpts,
          ),
        "Hologram.MisuseError",
        misuse("{:ok, :done, :extra}"),
      );

      assert.deepStrictEqual(Batches.current().writes, []);
      assert.isNull(LocalDatabase.getRow(TASK, ID_1));
    });

    it("raises for a function returning a bare :error", () => {
      assertBoxedError(
        () =>
          transaction(
            fun(() => Type.atom("error")),
            noOpts,
          ),
        "Hologram.MisuseError",
        misuse(":error"),
      );
    });

    it("raises for a function that waits, and takes back its writes", () => {
      assertBoxedError(
        () =>
          transaction(
            fun(async () => {
              creating("alpha");

              return Type.atom("ok");
            }),
            noOpts,
          ),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the anonymous function in MyModule",
          "it was called from Hologram.DB.transaction/2, which can't wait for it",
        ),
      );

      assert.deepStrictEqual(Batches.current().writes, []);
      assert.isNull(LocalDatabase.getRow(TASK, ID_1));
    });

    it("raises for compiled code that waits, and takes back its writes", async () => {
      const waitingCallback = fun(() => {
        creating("alpha");

        return Scheduler.callEntry(() => Scheduler.waitForMessage(null), []);
      });

      // Run as a process, as an action is, which could wait outside the callback.
      const entry = (stack) => {
        assertBoxedError(
          () => transaction(waitingCallback, noOpts),
          "Hologram.MisuseError",
          buildCantWaitHereErrorMsg(
            "wait for a message",
            "a callback passed to Hologram.DB.transaction/2",
          ),
        );

        assert.deepStrictEqual(Batches.current().writes, []);
        assert.isNull(LocalDatabase.getRow(TASK, ID_1));

        return stack.pop();
      };

      const process = Object.assign(() => assert.fail("made a plain call"), {
        entry,
      });

      await Scheduler.start(process, []);
    });

    it("answers the reason a rollback named", () => {
      assert.deepStrictEqual(
        transaction(
          fun(() => rollback(Type.atom("locked"))),
          noOpts,
        ),
        Type.tuple([Type.atom("error"), Type.atom("locked")]),
      );
    });

    it("takes back the writes a rollback undoes", () => {
      transaction(
        fun(() => {
          creating("alpha");

          return rollback(Type.atom("locked"));
        }),
        noOpts,
      );

      assert.deepStrictEqual(Batches.current().writes, []);
      assert.isNull(LocalDatabase.getRow(TASK, ID_1));
    });

    // The action's own writes are not the transaction's to take back - only what it opened over.
    it("leaves the writes made before it alone", () => {
      creating("before");

      transaction(
        fun(() => {
          create(Model.box(TASK, {done: false, id: ID_2, title: "inside"}));

          return rollback(Type.atom("locked"));
        }),
        noOpts,
      );

      assert.equal(Batches.current().writes.length, 1);
      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
      assert.isNull(LocalDatabase.getRow(TASK, ID_2));
    });

    it("takes back the writes a raise undoes, and re-raises", () => {
      assertBoxedError(
        () =>
          transaction(
            fun(() => {
              creating("alpha");

              return Interpreter.raiseArgumentError("boom");
            }),
            noOpts,
          ),
        "ArgumentError",
        "boom",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    // A nested rollback stops at its own layer, and the enclosing transaction carries on.
    it("undoes what a nested rollback wrote and nothing more", () => {
      const result = transaction(
        fun(() => {
          creating("outer");

          const inner = transaction(
            fun(() => {
              create(Model.box(TASK, {done: false, id: ID_2, title: "inner"}));

              return rollback(Type.atom("nope"));
            }),
            noOpts,
          );

          return Type.tuple([Type.atom("ok"), inner]);
        }),
        noOpts,
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.atom("ok"),
          Type.tuple([Type.atom("error"), Type.atom("nope")]),
        ]),
      );

      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
      assert.isNull(LocalDatabase.getRow(TASK, ID_2));
    });

    it("undoes what a nested {:error, reason} wrote and nothing more", () => {
      const result = transaction(
        fun(() => {
          creating("outer");

          const inner = transaction(
            fun(() => {
              create(Model.box(TASK, {done: false, id: ID_2, title: "inner"}));

              return Type.tuple([Type.atom("error"), Type.atom("nope")]);
            }),
            noOpts,
          );

          return Type.tuple([Type.atom("ok"), inner]);
        }),
        noOpts,
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.atom("ok"),
          Type.tuple([Type.atom("error"), Type.atom("nope")]),
        ]),
      );

      assert.equal(Batches.current().writes.length, 1);
      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
      assert.isNull(LocalDatabase.getRow(TASK, ID_2));
    });

    it("takes the arity-one spelling too", () => {
      assert.deepStrictEqual(
        Elixir_Hologram_DB["transaction/1"](
          fun(() => Type.tuple([Type.atom("ok"), Type.atom("done")])),
        ),
        Type.tuple([Type.atom("ok"), Type.atom("done")]),
      );
    });

    it("applies the result rule to the arity-one spelling too", () => {
      transaction(
        fun(() => {
          creating("before");

          return Type.atom("ok");
        }),
        noOpts,
      );

      assertBoxedError(
        () => Elixir_Hologram_DB["transaction/1"](fun(() => Type.atom("done"))),
        "Hologram.MisuseError",
        misuse(":done"),
      );

      assert.deepStrictEqual(
        Elixir_Hologram_DB["transaction/1"](
          fun(() => {
            create(Model.box(TASK, {done: false, id: ID_2, title: "inside"}));

            return Type.tuple([Type.atom("error"), Type.atom("nope")]);
          }),
        ),
        Type.tuple([Type.atom("error"), Type.atom("nope")]),
      );

      assert.equal(Batches.current().writes.length, 1);
      assert.isNull(LocalDatabase.getRow(TASK, ID_2));
    });

    it("raises for a rollback outside a transaction", () => {
      assertBoxedError(
        () => rollback(Type.atom("locked")),
        "Hologram.MisuseError",
        "cannot rollback - not inside a transaction",
      );
    });

    it("raises for a rollback after its transaction returned", () => {
      transaction(
        fun(() => Type.atom("ok")),
        noOpts,
      );

      assertBoxedError(
        () => rollback(Type.atom("locked")),
        "Hologram.MisuseError",
        "cannot rollback - not inside a transaction",
      );
    });
  });

  describe("a write that takes the batch over its size limit", () => {
    const ACTOR = "02wLIRxqmq3AUo6vl2OW3G";

    const maxBatchSize = Config.maxBatchSize;

    const creating = (id, title) =>
      create(Model.box(TASK, {done: false, id, title}));

    const held = () => Model.box(TASK, LocalDatabase.getRow(TASK, ID_2));

    const fun = (body) =>
      clauseFunFixture(
        0,
        [{params: (_context) => [], guards: [], body}],
        contextFixture(),
      );

    beforeEach(() => {
      LocalDatabase.actorKey = ACTOR;
      LocalDatabase.actorEntityId = ACTOR;
      LocalDatabase.putRow(
        TASK,
        row(ID_2, {$revisions: {done: 10, title: 11}}),
      );

      Batches.open("todos");
      creating(ID_1, "before");
    });

    afterEach(() => {
      Config.maxBatchSize = maxBatchSize;
    });

    // Leaves room for half of the long title.
    const limitToShortWrites = () => {
      Config.maxBatchSize =
        Buffer.byteLength(JSON.stringify(Batches.current().writes)) + 500;
    };

    const longTitle = "x".repeat(1_000);

    it("refuses a create", () => {
      assertBatchLimit(() => creating(TAG_1, "alpha"));
    });

    it("refuses a create together with the grants its creator takes", () => {
      const before = Batches.current().writes.length;

      assertBatchLimit(() =>
        create(Model.box(NOTE, {id: TAG_1, title: "alpha"})),
      );

      assert.equal(Batches.current().writes.length, before + 2);
    });

    it("refuses an update together with its edges", () => {
      const before = Batches.current().writes.length;

      assertBatchLimit(() =>
        update(
          addRelationship(
            putAttribute(
              held(),
              predicates([["title", Type.bitstring("alpha")]]),
            ),
            Type.atom("tags"),
            Type.bitstring(TAG_1),
          ),
        ),
      );

      assert.equal(Batches.current().writes.length, before + 2);
    });

    // More edges than the engine can spread into one call. Building and sending them takes
    // over 2s on slow CI runners, so the test gets a longer time limit.
    it("raises the error for an update of any number of edges", () => {
      const added = addRelationship(
        held(),
        Type.atom("tags"),
        Type.bitstring(TAG_1),
      );

      const meta = field(added, "__meta__");
      const ops = field(meta, "relationship_ops");

      // Filled in one map, since each stage call copies the struct.
      const pairs = [];

      for (let index = 0; index < 150_000; index += 1) {
        const id = Type.bitstring(`02w${String(index).padStart(19, "0")}`);
        const key = Type.tuple([Type.atom("tags"), id]);

        pairs.push([key, Type.atom("add")]);
      }

      const entity = Type.mapPut(
        added,
        Type.atom("__meta__"),
        Type.mapPut(
          meta,
          Type.atom("relationship_ops"),
          Type.map([...Type.mapEntries(ops), ...pairs]),
        ),
      );

      const before = [...Batches.current().writes];

      assert.throws(
        () => update(entity),
        HologramBoxedError,
        /too big to send/,
      );
      assert.deepStrictEqual(Batches.current().writes, before);
    }).timeout(10_000);

    it("refuses a write over the limit the app set below the server's", () => {
      const {writes} = Batches.current();
      const before = [...writes];

      creating(TAG_1, "alpha");
      const size = Buffer.byteLength(JSON.stringify(writes));
      writes.length = before.length;

      globalThis.Hologram.config.maxBatchSize = size - 1;

      try {
        assertBoxedError(
          () => creating(TAG_1, "alpha"),
          "Hologram.WriteBatchTooLargeError",
          `this action's writes are too big to send: ${size} bytes, and the limit is ${size - 1} bytes - make them in smaller actions`,
        );

        assert.deepStrictEqual(writes, before);
      } finally {
        delete globalThis.Hologram.config.maxBatchSize;
      }
    });

    it("refuses an update by id", () => {
      assertBatchLimit(() =>
        updateById(
          task,
          Type.bitstring(ID_2),
          predicates([["title", Type.bitstring("alpha")]]),
        ),
      );
    });

    it("refuses a delete", () => {
      assertBatchLimit(() => deleteById(task, Type.bitstring(ID_2)));
    });

    it("refuses a delete of a struct", () => {
      const entity = held();

      assertBatchLimit(() => deleteEntity(entity));
    });

    it("raises the same error from the bangs", () => {
      assertBatchLimit(() =>
        createBang(Model.box(TASK, {done: false, id: TAG_1, title: "alpha"})),
      );

      assertBatchLimit(() =>
        updateBang(
          putAttribute(
            held(),
            predicates([["title", Type.bitstring("alpha")]]),
          ),
        ),
      );

      assertBatchLimit(() =>
        updateByIdBang(
          task,
          Type.bitstring(ID_2),
          predicates([["title", Type.bitstring("alpha")]]),
        ),
      );

      assertBatchLimit(() => deleteBang(task, Type.bitstring(ID_2)));
    });

    it("leaves no trace of the refused write in the database", () => {
      limitToShortWrites();

      assert.throws(() => creating(TAG_1, longTitle));

      assert.isNull(LocalDatabase.getRow(TASK, TAG_1));
      assert.isNotNull(LocalDatabase.getRow(TASK, ID_1));
    });

    it("lets a smaller write through once the error is rescued", () => {
      limitToShortWrites();

      assert.throws(() => creating(TAG_1, longTitle));
      creating(TAG_2, "short");

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_id),
        [ID_1, TAG_2],
      );
    });

    it("rolls back the transaction it raises out of", () => {
      limitToShortWrites();

      assert.throws(() =>
        transaction(
          fun(() => {
            creating(TAG_1, "short");
            creating(TAG_2, longTitle);

            return Type.atom("ok");
          }),
          Type.list([]),
        ),
      );

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_id),
        [ID_1],
      );
    });

    it("has the room back after a rollback", () => {
      limitToShortWrites();

      const title = "x".repeat(300);

      transaction(
        fun(() => {
          creating(TAG_1, title);

          return rollback(Type.atom("locked"));
        }),
        Type.list([]),
      );

      creating(TAG_2, title);

      assert.deepStrictEqual(
        Batches.current().writes.map((write) => write.entity_id),
        [ID_1, TAG_2],
      );
    });
  });

  // What such an action reads now is the new user's, and its batch is the previous user's.
  describe("a write by an action whose user changed while it was suspended", () => {
    const message = (verb) =>
      `${verb} was called after the logged-in user changed while this action was suspended - writes made for the new user belong in a new action`;

    const noOpts = Type.list([]);

    const creating = () =>
      create(
        Model.box(TASK, {
          done: false,
          id: "02wLIRxqmq3AUo6vl2OW3F",
          title: "alpha",
        }),
      );

    const fun = (body) =>
      clauseFunFixture(
        0,
        [{params: (_context) => [], guards: [], body}],
        contextFixture(),
      );

    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(1_756_100_000_123);

      LocalDatabase.actorKey = "i1";
      Batches.open("todos");

      LocalDatabase.putRow(TASK, {
        done: false,
        id: ID_1,
        title: "Draft copy",
        $revisions: {done: 10, title: 11},
      });

      LocalDatabase.actorKey = "i2";
    });

    afterEach(() => {
      timers.restore();
    });

    it("refuses a create", () => {
      assertBoxedError(
        () => creating(),
        "Hologram.MisuseError",
        message("create"),
      );
    });

    // What it read while the other user was signed in was theirs.
    it("refuses a write once the user who started the action is back", () => {
      LocalDatabase.actorKey = "i1";

      assertBoxedError(
        () => creating(),
        "Hologram.MisuseError",
        message("create"),
      );
    });

    it("refuses an update", () => {
      assertBoxedError(
        () =>
          updateById(
            task,
            Type.bitstring(ID_1),
            Type.map([[Type.atom("title"), Type.bitstring("Ship it")]]),
          ),
        "Hologram.MisuseError",
        message("update"),
      );
    });

    it("refuses a delete", () => {
      assertBoxedError(
        () => deleteById(task, Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        message("delete"),
      );
    });

    it("refuses a transaction", () => {
      assertBoxedError(
        () =>
          transaction(
            fun(() => Type.atom("done")),
            noOpts,
          ),
        "Hologram.MisuseError",
        message("transaction"),
      );
    });

    it("adds nothing to the previous user's batch", () => {
      try {
        creating();
      } catch {
        // The refusal is what the tests above pin.
      }

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    // UNDEFINED is what a mount leaves when its data names no actor, and a visitor's batch is
    // stamped null.
    it("takes a visitor named as undefined for the same visitor", () => {
      Batches.discard();
      LocalDatabase.actorKey = null;
      Batches.open("todos");
      LocalDatabase.actorKey = undefined;

      creating();

      assert.equal(Batches.current().writes.length, 1);
    });
  });

  describe("in a spawned process", () => {
    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(1_756_100_000_123);

      LocalDatabase.putRow(TASK, {
        done: false,
        id: ID_1,
        title: "Draft copy",
        $revisions: {done: 10, title: 11},
      });

      Batches.open("todos");
    });

    afterEach(() => {
      timers.restore();
    });

    const id = Type.bitstring(ID_1);
    const title = [[Type.atom("title"), Type.bitstring("Ship it")]];

    const held = () => Model.box(TASK, {done: false, id: ID_1, title: "x"});
    const added = () => Model.box(TASK, {done: false, id: ID_2, title: "x"});
    const changed = () => putAttribute(held(), Type.map(title));

    const fun = (body) =>
      clauseFunFixture(
        0,
        [{params: (_context) => [], guards: [], body}],
        contextFixture(),
      );

    const verbs = [
      ["create/1", "create", () => create(added())],
      ["create!/1", "create", () => createBang(added())],
      ["update/1", "update", () => update(changed())],
      ["update!/1", "update", () => updateBang(changed())],
      ["update/3", "update", () => updateById(task, id, Type.map(title))],
      ["update!/3", "update", () => updateByIdBang(task, id, Type.map(title))],
      ["delete/1", "delete", () => deleteEntity(held())],
      ["delete!/1", "delete", () => deleteEntityBang(held())],
      ["delete/2", "delete", () => deleteById(task, id)],
      ["delete!/2", "delete", () => deleteBang(task, id)],
      [
        "transaction/2",
        "transaction",
        () =>
          transaction(
            fun(() => {
              create(added());

              return Type.atom("ok");
            }),
            Type.list([]),
          ),
      ],
    ];

    for (const [name, verb, write] of verbs) {
      it(`refuses ${name}`, () => {
        assertWriteRefusedInProcess(write, verb);
      });
    }

    it("answers read/1", () => {
      assert.deepStrictEqual(
        runInProcess(() => read(task)),
        read(task),
      );

      assert.equal(Type.listLength(read(task)), 1);
    });

    it("answers read/2", () => {
      const result = runInProcess(() => readById(task, id));

      assert.deepStrictEqual(
        field(result, "title"),
        Type.bitstring("Draft copy"),
      );
    });
  });

  describe("the bangs", () => {
    let timers;

    beforeEach(() => {
      timers = sinon.useFakeTimers(1_756_100_000_123);
      Batches.open("todos");

      LocalDatabase.putRow(TASK, {
        done: false,
        id: ID_1,
        title: "Draft copy",
        $revisions: {done: 10, title: 11},
      });
    });

    afterEach(() => {
      timers.restore();
    });

    const held = () => Model.box(TASK, LocalDatabase.getRow(TASK, ID_1));

    const pairs = (values) =>
      Type.list(
        values.map(([name, value]) => Type.tuple([Type.atom(name), value])),
      );

    it("answers the written row when the write passes", () => {
      const result = createBang(
        Model.box(TASK, {done: false, id: ID_2, title: "alpha"}),
      );

      assert.deepStrictEqual(field(result, "title"), Type.bitstring("alpha"));
    });

    it("answers the entity when an update passes", () => {
      const result = updateBang(
        putAttribute(held(), pairs([["title", Type.bitstring("x")]])),
      );

      assert.deepStrictEqual(result, held());
      assert.deepStrictEqual(field(result, "title"), Type.bitstring("x"));
    });

    it("answers the entity when an update by id passes", () => {
      const result = updateByIdBang(
        task,
        Type.bitstring(ID_1),
        Type.map([[Type.atom("title"), Type.bitstring("x")]]),
      );

      assert.deepStrictEqual(result, held());
      assert.deepStrictEqual(field(result, "title"), Type.bitstring("x"));
    });

    // The raised struct's message and reason, for each bang that names a row.
    const assertNotFound = (fun, message) => {
      try {
        fun();
        assert.fail("expected a raise");
      } catch (error) {
        assert.equal(Model.structTypeName(error.struct), "Hologram.WriteError");

        assert.equal(Bitstring.toText(field(error.struct, "message")), message);

        assert.deepStrictEqual(
          field(error.struct, "reason"),
          Type.atom("entity_not_found"),
        );
      }
    };

    it("raises from update!/1 for a row this client does not hold", () => {
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});

      assertNotFound(
        () =>
          updateBang(
            putAttribute(absent, pairs([["title", Type.bitstring("y")]])),
          ),
        `cannot update MyApp.Task "${ID_2}" - no entity with that id`,
      );
    });

    it("raises from update!/3 for a row this client does not hold", () => {
      assertNotFound(
        () =>
          updateByIdBang(
            task,
            Type.bitstring(ID_2),
            Type.map([[Type.atom("title"), Type.bitstring("y")]]),
          ),
        `cannot update MyApp.Task "${ID_2}" - no entity with that id`,
      );
    });

    it("raises from delete!/1 for a row this client does not hold", () => {
      const absent = Model.box(TASK, {done: false, id: ID_2, title: "x"});

      assertNotFound(
        () => deleteEntityBang(absent),
        `cannot delete MyApp.Task "${ID_2}" - no entity with that id`,
      );
    });

    it("raises from delete!/2 for a row this client does not hold", () => {
      assertNotFound(
        () => deleteBang(task, Type.bitstring(ID_2)),
        `cannot delete MyApp.Task "${ID_2}" - no entity with that id`,
      );
    });

    it("raises from delete!/1 for a value that is not an entity struct", () => {
      assertBoxedError(
        () => deleteEntityBang(Type.integer(42)),
        "Hologram.MisuseError",
        "delete takes an entity struct, got: 42",
      );
    });

    it("answers :ok from delete!/1 when a delete passes", () => {
      assert.deepStrictEqual(deleteEntityBang(held()), Type.atom("ok"));
    });

    it("answers :ok when a delete passes", () => {
      assert.deepStrictEqual(
        deleteBang(task, Type.bitstring(ID_1)),
        Type.atom("ok"),
      );
    });

    it("raises naming the type and describing each violated declaration", () => {
      assertBoxedError(
        () => createBang(Model.box(TASK, {done: false, id: ID_2, title: null})),
        "Hologram.WriteError",
        "cannot create MyApp.Task:\n  * attribute :title is required",
      );
    });

    it("raises describing a bound the value broke, quoting the value", () => {
      LocalDatabase.putRow(ITEM, {
        id: ID_2,
        stock: 3,
        $revisions: {stock: 12},
      });

      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      assertBoxedError(
        () =>
          updateBang(putAttribute(item, pairs([["stock", Type.integer(-1)]]))),
        "Hologram.WriteError",
        `cannot update MyApp.Item "${ID_2}":\n  * attribute :stock must be at least 0, got: -1`,
      );
    });

    it("says a length of 1 in the singular", () => {
      const entry = globalThis.Hologram.sync.model[TASK];

      entry.constraints = {...entry.constraints, title: {max_length: 1}};
      Model.reset();

      assertBoxedError(
        () => createBang(Model.box(TASK, {done: false, id: ID_2, title: "ab"})),
        "Hologram.WriteError",
        'cannot create MyApp.Task:\n  * attribute :title must be at most 1 character, got: "ab"',
      );
    });

    it("raises for a type-indexed update, quoting the changes it was given", () => {
      assertBoxedError(
        () =>
          updateByIdBang(
            task,
            Type.bitstring(ID_1),
            Type.map([[Type.atom("title"), Type.nil()]]),
          ),
        "Hologram.WriteError",
        `cannot update MyApp.Task "${ID_1}":\n  * attribute :title is required`,
      );
    });

    it("carries the violations it raised on as its reason", () => {
      try {
        createBang(Model.box(TASK, {done: false, id: ID_2, title: null}));
        assert.fail("expected a raise");
      } catch (error) {
        const reason = field(error.struct, "reason");

        assert.deepStrictEqual(
          reason,
          Type.map([[Type.atom("title"), Type.list([Type.atom("required")])]]),
        );
      }
    });

    it("names the struct it raises", () => {
      try {
        createBang(Model.box(TASK, {done: false, id: ID_2, title: null}));
        assert.fail("expected a raise");
      } catch (error) {
        assert.equal(Model.structTypeName(error.struct), "Hologram.WriteError");
      }
    });

    // Two violations, so the ORDER is observable - the server sorts the boxed {field, reason}
    // pairs and this follows Elixir's own term order rather than a rule written twice.
    it("describes one line per violated declaration, in term order", () => {
      try {
        createBang(Model.box(TASK, {done: null, id: ID_2, title: null}));
        assert.fail("expected a raise");
      } catch (error) {
        const message = Bitstring.toText(field(error.struct, "message"));

        assert.equal(
          message,
          "cannot create MyApp.Task:\n" +
            "  * attribute :done is required\n" +
            "  * attribute :title is required",
        );
      }
    });
  });

  describe("big integers, written and read", () => {
    const ids = (rows) =>
      Array.from(Type.listItems(rows), (item) => field(item, "id"));

    beforeEach(() => {
      Deltas.apply({
        put_entity: {
          [ITEM]: [
            {id: ID_1, stock: "9007199254740992"},
            {id: ID_2, stock: "9007199254740993"},
          ],
        },
      });
    });

    it("reads a row's big integer exactly", () => {
      const item = Model.box(ITEM, LocalDatabase.getRow(ITEM, ID_2));

      assert.strictEqual(
        Type.integerToBigInt(field(item, "stock")),
        9007199254740993n,
      );
    });

    it("tells two neighbours apart in a filter", () => {
      const result = read(
        filter(
          Type.alias(ITEM),
          predicates([["stock", Type.integer(9007199254740993n)]]),
        ),
      );

      assert.deepStrictEqual(ids(result), [Type.bitstring(ID_2)]);
    });

    it("orders two neighbours", () => {
      const result = read(
        sort(
          Type.alias(ITEM),
          Type.list([Type.tuple([Type.atom("stock"), Type.atom("desc")])]),
        ),
      );

      assert.deepStrictEqual(ids(result), [
        Type.bitstring(ID_2),
        Type.bitstring(ID_1),
      ]);
    });
  });

  const lazyMsg = `DB.read can't answer the query: it reads ${TASK} (sync_mode: :lazy), and the browser holds only the rows its derived fields loaded. For the rows on screen, read the field loading them, like component.derived.products. To show other rows, set the state a field's query reads, so that the field loads them. For anything else, read them in a command.`;

  describe("read/1", () => {
    it("answers every row of a type as a list of structs", () => {
      LocalDatabase.putRow(TASK, row(ID_1));
      LocalDatabase.putRow(TASK, row(ID_2, {title: "Ship it"}));

      const result = read(task);

      assert.equal(Type.listLength(result), 2);
    });

    it("answers an empty list when the type holds nothing", () => {
      assert.deepStrictEqual(read(task), Type.list([]));
    });

    // A stored row a page's render left out was deleted or changed since.
    it("answers the rows of the page until the tab has caught up with its render", () => {
      const spell = (query) =>
        QuerySpelling.spell(DataLayer.normalizeQuery(query));

      LocalDatabase.adoptSyncTokensDigest("digest-1");
      LocalDatabase.putRow(TASK, row(ID_1));
      LocalDatabase.putRow(TASK, row(ID_2));

      PageAnswers.file({
        syncAnswers: {[spell(task)]: [ID_2]},
        syncLogSeq: 50,
        syncPoint: "50",
        syncRebuildSeq: 0,
        syncTokensDigest: "digest-1",
      });

      const ids = (result) =>
        Type.listToArray(result).map((entity) => field(entity, "id"));

      assert.deepStrictEqual(ids(read(task)), [Type.bitstring(ID_2)]);

      LocalDatabase.markTypesSynced([TASK]);
      LocalDatabase.raiseTypeFinal([TASK], 50);

      assert.equal(Type.listToArray(read(task)).length, 2);
    });

    // The rows of a type sync never sends are never kept current, so reading them is refused.
    it("refuses a query reading a type sync doesn't send", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      assertBoxedError(
        () => read(task),
        "Hologram.MisuseError",
        `DB.read can't answer the query: it reads ${TASK}, which browser code never names, so sync never sends its rows - name the entity type, or the relationship or derived field leading to it, as written in browser code, like include(project) or %Project{}`,
      );
    });

    // The browser never holds a server-only value, so a filter on one can't be answered from the
    // local rows. That refusal is told first, as a derived field's is, though the type doesn't sync
    // either.
    it("refuses a query filtering on a server-only attribute", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      const doc = Type.alias(DOC);

      assertBoxedError(
        () =>
          read(filter(doc, predicates([["api_token", Type.bitstring("x")]]))),
        "Hologram.MisuseError",
        `DB.read can't answer the query: it filters or sorts on server_only attributes (${DOC} :api_token) - the client never holds those values, so it could not evaluate the reference locally. Drop the reference, or read the rows in init/3 or a command, through the trusted backend API.`,
      );
    });

    // The browser holds only the rows of a lazy type its derived fields loaded.
    it("refuses a query reading a lazy type", () => {
      globalThis.Hologram.sync.lazyTypes = [TASK];

      for (const query of [task, one(task), count(task)]) {
        assertBoxedError(() => read(query), "Hologram.MisuseError", lazyMsg);
      }
    });

    // Naming a lazy type in browser code wouldn't let it be read here either.
    it("tells a lazy type before a type sync doesn't send", () => {
      globalThis.Hologram.sync.lazyTypes = [TASK];
      globalThis.Hologram.sync.syncedTypes = [];

      assertBoxedError(() => read(task), "Hologram.MisuseError", lazyMsg);
    });

    it("answers a query of another type than the lazy ones", () => {
      globalThis.Hologram.sync.lazyTypes = [NOTE];

      LocalDatabase.putRow(TASK, row(ID_1));

      assert.equal(Type.listLength(read(task)), 1);
    });

    it("answers the rows a filter admits", () => {
      LocalDatabase.putRow(TASK, row(ID_1));
      LocalDatabase.putRow(TASK, row(ID_2, {done: true}));

      const result = read(
        filter(task, predicates([["done", Type.boolean(true)]])),
      );

      assert.equal(Type.listLength(result), 1);
      assert.deepStrictEqual(
        field(Type.listHead(result), "id"),
        Type.bitstring(ID_2),
      );
    });

    it("answers one struct for a single-result query", () => {
      LocalDatabase.putRow(TASK, row(ID_1));

      const result = read(
        one(filter(task, predicates([["id", Type.bitstring(ID_1)]]))),
      );

      assert.deepStrictEqual(
        field(result, "title"),
        Type.bitstring("Draft copy"),
      );
    });

    it("answers nil for a single-result query matching nothing", () => {
      assert.deepStrictEqual(read(one(task)), Type.nil());
    });

    it("answers a number for a counting query", () => {
      LocalDatabase.putRow(TASK, row(ID_1));
      LocalDatabase.putRow(TASK, row(ID_2));

      assert.deepStrictEqual(read(count(task)), Type.integer(2));
    });

    // The whole point of reading through the overlay: an action writes on one line and reads it
    // back on the next, before anything has been sent.
    it("reads a row a pending write created", () => {
      const batch = Batches.open("todos");

      batch.append({
        entity_id: ID_1,
        entity_type: TASK,
        new_data: {done: false, title: "Mine, unsent"},
        op: "create",
        stamp: 1_756_100_000_123_000,
      });

      const result = read(one(task));

      assert.deepStrictEqual(
        field(result, "title"),
        Type.bitstring("Mine, unsent"),
      );
    });

    it("does not read a row a pending write deleted", () => {
      LocalDatabase.putRow(TASK, row(ID_1));

      const batch = Batches.open("todos");

      batch.append({
        entity_id: ID_1,
        entity_type: TASK,
        op: "delete",
        stamp: 1,
      });

      assert.deepStrictEqual(read(task), Type.list([]));
    });
  });

  describe("read/2", () => {
    it("refuses a type sync doesn't send, as read/1 does", () => {
      globalThis.Hologram.sync.syncedTypes = [];

      assertBoxedError(
        () => readById(task, Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        `DB.read can't answer the query: it reads ${TASK}, which browser code never names, so sync never sends its rows - name the entity type, or the relationship or derived field leading to it, as written in browser code, like include(project) or %Project{}`,
      );
    });

    it("refuses a lazy type, as read/1 does", () => {
      globalThis.Hologram.sync.lazyTypes = [TASK];

      assertBoxedError(
        () => readById(task, Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        lazyMsg,
      );
    });

    it("answers the row with the given id", () => {
      LocalDatabase.putRow(TASK, row(ID_1));

      const result = readById(task, Type.bitstring(ID_1));

      assert.deepStrictEqual(field(result, "id"), Type.bitstring(ID_1));
    });

    it("answers nil when no row has the given id", () => {
      LocalDatabase.putRow(TASK, row(ID_1));

      assert.deepStrictEqual(readById(task, Type.bitstring(ID_2)), Type.nil());
    });

    it("reads a row a pending write created", () => {
      const batch = Batches.open("todos");

      batch.append({
        entity_id: ID_1,
        entity_type: TASK,
        new_data: {done: false, title: "Mine, unsent"},
        op: "create",
        stamp: 1_756_100_000_123_000,
      });

      assert.deepStrictEqual(
        field(readById(task, Type.bitstring(ID_1)), "title"),
        Type.bitstring("Mine, unsent"),
      );
    });

    it("raises when the id is not a canonical entity id", () => {
      assertBoxedError(
        () => readById(task, Type.bitstring("nope")),
        "Hologram.MisuseError",
        'invalid id "nope" - entity ids are strings of 22 base62 characters',
      );

      const uuid = Utils.entityIdToUuid(ID_1);

      assertBoxedError(
        () => readById(task, Type.bitstring(uuid)),
        "Hologram.MisuseError",
        `invalid id "${uuid}" - entity ids are strings of 22 base62 characters`,
      );
    });

    it("raises when the first argument is not an entity type module", () => {
      const term = filter(task, predicates([["done", Type.boolean(true)]]));

      assertBoxedError(
        () => readById(term, Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        "%Hologram.Query{entity: MyApp.Task, filter: [{:done, :==, true}]} is not an entity type module - a by-id read takes the entity type, a query term is read with read/1",
      );
    });

    // A module name this build carries no entity for reaches the second half of the check, where
    // a query term is refused by the first.
    it("raises when the module names no entity type this build carries", () => {
      assertBoxedError(
        () => readById(Type.alias("MyApp.Nope"), Type.bitstring(ID_1)),
        "Hologram.MisuseError",
        "MyApp.Nope is not an entity type module - a by-id read takes the entity type, a query term is read with read/1",
      );
    });
  });
});
