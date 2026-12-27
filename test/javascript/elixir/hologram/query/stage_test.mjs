"use strict";

import {
  assert,
  assertBoxedError,
  clauseFunFixture,
  contextFixture,
  deepTermFixture,
  defineRuntimeGlobals,
  narrowedInclude,
} from "../../../support/helpers.mjs";

import Bitstring from "../../../../../assets/js/bitstring.mjs";
import Elixir_Hologram_Query_Stage, {
  structFromTerm,
} from "../../../../../assets/js/elixir/hologram/query/stage.mjs";
import Inspector from "../../../../../assets/js/inspector.mjs";
import Interpreter from "../../../../../assets/js/interpreter.mjs";
import Model from "../../../../../assets/js/model.mjs";
import Type from "../../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Mirrors the corresponding describes of test/elixir/hologram/query/stage_test.exs, case for case
// and with the same raise messages. What differs is the term: these stages build the plain term
// the client's kernel evaluates, where the Elixir ones build a boxed map keyed by atoms.
describe("Elixir_Hologram_Query_Stage", () => {
  let originalStructFromQueryTerm;
  let originalSync;

  const BINDER = "MyApp.Binder";
  const BOARD = "MyApp.Board";
  const BOOKING = "MyApp.Booking";
  const CHANNEL = "MyApp.Channel";
  const ITEM = "MyApp.Item";
  const LABEL = "MyApp.Label";
  const MESSAGE = "MyApp.Message";
  const NOTIFY = "MyApp.Jobs.Notify";
  const ORDER = "MyApp.Order";
  const TOPIC = "MyApp.Topic";
  const GADGET = "MyApp.Gadget";
  const POST = "MyApp.Post";
  const PROJECT = "MyApp.Project";
  const ROOM = "MyApp.Room";
  const SHELF = "MyApp.Shelf";
  const TASK = "MyApp.Task";
  const USER = "MyApp.User";
  const VAULT = "MyApp.Vault";

  const booking = Type.alias(BOOKING);
  const post = Type.alias(POST);
  const project = Type.alias(PROJECT);
  const room = Type.alias(ROOM);
  const task = Type.alias(TASK);
  const user = Type.alias(USER);

  const addRelationship = Elixir_Hologram_Query_Stage["add_relationship/3"];
  const count = Elixir_Hologram_Query_Stage["count/1"];
  const deleteRelationship =
    Elixir_Hologram_Query_Stage["delete_relationship/3"];
  const decrement = Elixir_Hologram_Query_Stage["decrement/3"];
  const increment = Elixir_Hologram_Query_Stage["increment/3"];
  const filter = Elixir_Hologram_Query_Stage["filter/2"];
  const filterHinted = Elixir_Hologram_Query_Stage["filter/3"];
  const include = Elixir_Hologram_Query_Stage["include/2"];
  const includeHinted = Elixir_Hologram_Query_Stage["include/3"];
  const normalize = Elixir_Hologram_Query_Stage["normalize/1"];
  const one = Elixir_Hologram_Query_Stage["one/1"];
  const skip = Elixir_Hologram_Query_Stage["skip/2"];
  const sort = Elixir_Hologram_Query_Stage["sort/2"];
  const sortHinted = Elixir_Hologram_Query_Stage["sort/3"];
  const take = Elixir_Hologram_Query_Stage["take/2"];
  const trust = Elixir_Hologram_Query_Stage["trust/1"];
  const putAttribute = Elixir_Hologram_Query_Stage["put_attribute/2"];
  const putAttributeValue = Elixir_Hologram_Query_Stage["put_attribute/3"];

  const baseTerm = (entityType) => ({
    cardinality: "set",
    entity: entityType,
    filter: [],
    include: {},
    skip: null,
    sort: [],
    take: null,
  });

  const freshTerm = baseTerm(TASK);

  // A list of the hints the query macros leave for the stages, each given as the fields of its
  // tuple: the position, the depth, the name as the data form holds it and the fix, or null.
  const hints = (...entries) =>
    Type.list(
      entries.map(([position, depth, name, fix]) =>
        Type.tuple([
          Type.atom(position),
          Type.integer(depth),
          name,
          fix === null ? Type.nil() : Type.bitstring(fix),
          Type.list(),
        ]),
      ),
    );

  // An or: entry's value - a list of predicate lists, each given as the pairs predicates/1 takes.
  const disjunction = (...alternatives) =>
    Type.list(alternatives.map(predicates));

  // An entity struct as a stage meets one: what a query read, boxed the way every result is.
  const entity = (entityType, row = {}) =>
    Model.box(entityType, {id: "t1", ...row});

  // Adds a job type with the given relationships, baked empty in a model with no user entity type.
  const declareJob = (relationships) => {
    globalThis.Hologram.sync.model[NOTIFY] = {
      attributes: {actor_kind: "enum", id: "id", status: "enum"},
      constraints: {},
      defaults: {},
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
      relationships,
      serverOnly: [],
    };

    Model.reset();
  };

  const edgeOps = (struct) =>
    field(field(struct, "__meta__"), "relationship_ops");

  const ops = (struct) => field(field(struct, "__meta__"), "attribute_ops");

  const field = (struct, name) => Type.mapGet(struct, Type.atom(name));

  const predicates = (pairs) =>
    Type.list(
      pairs.map(([name, value]) => Type.tuple([Type.atom(name), value])),
    );

  // A function in a pinned include spec is an ordinary Elixir function, so it arrives boxed.
  const boxedFunction = (build) =>
    clauseFunFixture(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("related_query")],
          guards: [],
          body: (context) => build(context.vars.related_query),
        },
      ],
      contextFixture(),
    );

  beforeEach(() => {
    originalStructFromQueryTerm = Inspector.structFromQueryTerm;
    Inspector.structFromQueryTerm = structFromTerm;

    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        // The pairs an attribute comparison is checked over, a type of its own rather than more
        // attributes on TASK, whose known-name lists four assertions already pin.
        [BOOKING]: {
          attributes: {
            capacity: "integer",
            check_in: "date",
            check_out: "date",
            created_at: "datetime",
            external_ref: "uuid",
            guests: "integer",
            held_at: "datetime",
            id: "id",
            level: "enum",
            name: "string",
            note: "string",
            priority: "enum",
            rating: "float",
            tier: "enum",
            updated_at: "datetime",
          },
          enumValues: {
            level: ["low", "medium", "high"],
            priority: ["low", "medium", "high"],
            tier: ["low", "high"],
          },
          relationships: {
            assignee: {toMany: false, type: USER},
            owner: {toMany: false, type: USER},
          },
          serverOnly: [],
        },
        // A type declaring inverses of both kinds, read off MyApp.Message's reference field and,
        // for LABEL below, off its to-many - the stages only refuse writing or pathing through them.
        [CHANNEL]: {
          attributes: {id: "id", name: "string"},
          enumValues: {},
          inverses: {
            messages: {
              forward: "channel",
              reference: true,
              sort: [["position", "asc"]],
              toMany: true,
              type: "MyApp.Message",
            },
            topic: {
              forward: "channel",
              reference: true,
              sort: [],
              toMany: false,
              type: "MyApp.Topic",
            },
          },
          relationships: {owner: {toMany: false, type: USER}},
          serverOnly: [],
        },
        // A stored to-many declaring its order, the twin of the Elixir suite's
        // DeclaredStoredOrderFixture.
        [BINDER]: {
          attributes: {id: "id"},
          enumValues: {},
          relationships: {
            labels: {sort: [["name", "desc"]], toMany: true, type: LABEL},
          },
          serverOnly: [],
        },
        // An inverse set declaring a list order, a direction in it.
        [BOARD]: {
          attributes: {id: "id"},
          enumValues: {},
          inverses: {
            messages: {
              forward: "board",
              reference: true,
              sort: [
                ["position", "desc"],
                ["body", "asc"],
              ],
              toMany: true,
              type: "MyApp.Message",
            },
          },
          relationships: {},
          serverOnly: [],
        },
        // A counter type of its own rather than another attribute on TASK, whose known-name lists
        // four assertions already pin: count is a counter, priority is an optional integer and so
        // is not, and bio is there to be refused for its type.
        [ITEM]: {
          attributes: {
            bio: "string",
            count: "integer",
            created_at: "datetime",
            id: "id",
            priority: "integer",
            updated_at: "datetime",
          },
          constraints: {priority: {optional: true}},
          enumValues: {},
          relationships: {},
          serverOnly: [],
        },
        [LABEL]: {
          attributes: {id: "id", name: "string"},
          enumValues: {},
          inverses: {
            messages: {
              forward: "labels",
              reference: false,
              sort: [],
              toMany: true,
              type: "MyApp.Message",
            },
          },
          relationships: {},
          serverOnly: [],
        },
        // The stored side of CHANNEL's messages, so a path can reach the inverse on a later hop.
        [MESSAGE]: {
          attributes: {body: "string", id: "id", position: "integer"},
          enumValues: {},
          relationships: {channel: {toMany: false, type: CHANNEL}},
          serverOnly: [],
        },
        // A channel with a derived field of each kind, and its messages with derived values - the
        // twins of the Elixir suite's Module32 and Module33. A definition is what the kernel
        // evaluates, so the stages read none.
        [ROOM]: {
          attributes: {
            created_at: "datetime",
            id: "id",
            name: "string",
            updated_at: "datetime",
          },
          derived: {
            first_message: {
              definition: {value: null},
              entity: POST,
              kind: "one",
            },
            first_messages: {
              definition: {value: null},
              entity: POST,
              kind: "set",
            },
            message_count: {
              definition: {value: 0},
              kind: "scalar",
              type: "integer",
              values: null,
            },
            recent_messages: {
              definition: {value: null},
              entity: POST,
              kind: "set",
            },
          },
          enumValues: {},
          inverses: {
            messages: {
              forward: "channel",
              reference: true,
              sort: [["position", "asc"]],
              toMany: true,
              type: POST,
            },
          },
          relationships: {},
          serverOnly: [],
        },
        [POST]: {
          attributes: {
            body: "string",
            created_at: "datetime",
            id: "id",
            position: "integer",
            updated_at: "datetime",
          },
          derived: {
            channel_name: {
              definition: {value: null},
              kind: "scalar",
              type: "string",
              values: null,
            },
            later_count: {
              definition: {value: 0},
              kind: "scalar",
              type: "integer",
              values: null,
            },
            tier: {
              definition: {value: "low"},
              kind: "scalar",
              type: "enum",
              values: ["low", "high"],
            },
          },
          enumValues: {},
          relationships: {
            channel: {optional: true, toMany: false, type: ROOM},
          },
          serverOnly: [],
        },
        // The single inverse's side, so including CHANNEL's topic has a type to build a term for.
        [TOPIC]: {
          attributes: {id: "id", title: "string"},
          enumValues: {},
          relationships: {channel: {toMany: false, type: CHANNEL}},
          serverOnly: [],
        },
        // A set of an enum-carrying type, for comparisons across a quantifier's rows: floor declares
        // the items' priority values, tier others. any is an attribute named like a quantifier.
        [SHELF]: {
          attributes: {
            any: "boolean",
            floor: "enum",
            id: "id",
            tier: "enum",
          },
          enumValues: {
            floor: ["low", "medium", "high"],
            tier: ["low", "high"],
          },
          relationships: {items: {toMany: true, type: GADGET}},
          serverOnly: [],
        },
        [GADGET]: {
          attributes: {id: "id", priority: "enum"},
          enumValues: {priority: ["low", "medium", "high"]},
          relationships: {},
          serverOnly: [],
        },
        // An enum declaring a module as a value, beside a plain atom.
        [ORDER]: {
          attributes: {id: "id", state: "enum"},
          enumValues: {state: ["open", "Status.Done"]},
          relationships: {},
          serverOnly: [],
        },
        [PROJECT]: {
          attributes: {id: "id", name: "string"},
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
          relationships: {
            owner: {toMany: false, type: "MyApp.User"},
            tasks: {toMany: true, type: TASK},
          },
          serverOnly: [],
        },
        [TASK]: {
          attributes: {
            created_at: "datetime",
            done: "boolean",
            due_on: "date",
            id: "id",
            position: "integer",
            starts_at: "time",
            status: "enum",
            title: "string",
          },
          enumValues: {status: ["open", "blocked", "done"]},
          relationships: {},
          serverOnly: [],
        },
        // A counter the client is never shown, which reads back as the sentinel rather than as a
        // number it happens not to have.
        [VAULT]: {
          attributes: {balance: "integer", id: "id"},
          enumValues: {},
          relationships: {},
          serverOnly: ["balance"],
        },
        // A path ends at one of these - an enum, an integer, a boolean and a date pair beside the
        // string and the id the user stages read.
        [USER]: {
          attributes: {
            active: "boolean",
            email: "string",
            ends_on: "date",
            id: "id",
            level: "enum",
            logins: "integer",
            starts_on: "date",
          },
          enumValues: {level: ["low", "medium", "high"]},
          relationships: {
            manager: {toMany: false, type: USER},
            projects: {toMany: true, type: PROJECT},
          },
          serverOnly: [],
        },
      },
    };

    // Model reads an entry once and keeps it, so the model installed above is only what these
    // stages see if the entries another suite left behind go first - and the suites share these
    // type names while spelling them differently.
    Model.reset();
  });

  afterEach(() => {
    Inspector.structFromQueryTerm = originalStructFromQueryTerm;
    globalThis.Hologram.sync = originalSync;
  });

  describe("add_relationship/3", () => {
    const edge = (name, targetId, op) =>
      Type.map([
        [
          Type.tuple([Type.atom(name), Type.bitstring(targetId)]),
          Type.atom(op),
        ],
      ]);

    it("keeps the rest of the metadata", () => {
      const built = putAttribute(
        entity(PROJECT),
        predicates([["name", Type.bitstring("x")]]),
      );

      const result = addRelationship(
        built,
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("name"),
            Type.tuple([Type.atom("put"), Type.bitstring("x")]),
          ],
        ]),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "add"));
    });

    it("leaves the relationship's own field as it is", () => {
      const built = entity(PROJECT);

      const result = addRelationship(
        built,
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(field(result, "tasks"), field(built, "tasks"));
    });

    it("records an add operation for the edge", () => {
      const result = addRelationship(
        entity(PROJECT),
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "add"));
    });

    it("records one operation per edge, several edges coexisting", () => {
      const result = addRelationship(
        addRelationship(
          entity(PROJECT),
          Type.atom("tasks"),
          Type.bitstring("t1"),
        ),
        Type.atom("tasks"),
        Type.bitstring("t2"),
      );

      assert.deepStrictEqual(
        edgeOps(result),
        Type.map([
          [
            Type.tuple([Type.atom("tasks"), Type.bitstring("t1")]),
            Type.atom("add"),
          ],
          [
            Type.tuple([Type.atom("tasks"), Type.bitstring("t2")]),
            Type.atom("add"),
          ],
        ]),
      );
    });

    it("records the id of an entity", () => {
      const result = addRelationship(
        entity(PROJECT),
        Type.atom("tasks"),
        entity(TASK),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "add"));
    });

    it("records the id of an entity whose type the model leaves out", () => {
      const target = entity(TASK);

      delete globalThis.Hologram.sync.model[TASK];
      Model.reset();

      const result = addRelationship(
        entity(PROJECT),
        Type.atom("tasks"),
        target,
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "add"));
    });

    it("records one operation for an entity and its id", () => {
      const result = addRelationship(
        deleteRelationship(entity(PROJECT), Type.atom("tasks"), entity(TASK)),
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "add"));
    });

    it("replaces a delete operation recorded for the same edge", () => {
      const result = addRelationship(
        deleteRelationship(
          entity(PROJECT),
          Type.atom("tasks"),
          Type.bitstring("t1"),
        ),
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "add"));
    });

    it("raises on an inverse of a to-one", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(CHANNEL),
            Type.atom("messages"),
            Type.bitstring("m1"),
          ),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Channel - it reads the channel_id reference of MyApp.Message, so set that reference on the MyApp.Message row via put_attribute(:channel_id, id)",
      );
    });

    it("raises on a single inverse", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(CHANNEL),
            Type.atom("topic"),
            Type.bitstring("t1"),
          ),
        "Hologram.MisuseError",
        ":topic is an inverse relationship in MyApp.Channel - it reads the channel_id reference of MyApp.Topic, so set that reference on the MyApp.Topic row via put_attribute(:channel_id, id)",
      );
    });

    it("raises on an inverse of a to-many", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(LABEL),
            Type.atom("messages"),
            Type.bitstring("m1"),
          ),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Label - it reads the labels relationship of MyApp.Message, so record the edge on the MyApp.Message row via add_relationship(:labels, id)",
      );
    });

    it("raises the update refusal on a name the framework sets on a job", () => {
      for (const relationships of [
        {actor: {optional: true, toMany: false, type: USER}},
        {},
      ]) {
        declareJob(relationships);

        for (const name of ["actor", "actor_id", "status"]) {
          assertBoxedError(
            () =>
              addRelationship(
                entity(NOTIFY),
                Type.atom(name),
                Type.bitstring("u1"),
              ),
            "Hologram.MisuseError",
            `:${name} of MyApp.Jobs.Notify is set by the framework - an update can't change it`,
          );
        }
      }
    });

    it("raises on a to-one relationship name", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(PROJECT),
            Type.atom("owner"),
            Type.bitstring("u1"),
          ),
        "Hologram.MisuseError",
        ":owner is a to-one relationship in MyApp.Project - only to-many relationships hold edges - set its reference via put_attribute(:owner_id, id)",
      );
    });

    it("raises on an attribute name", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(PROJECT),
            Type.atom("name"),
            Type.bitstring("t1"),
          ),
        "Hologram.MisuseError",
        ":name is an attribute in MyApp.Project - only to-many relationships hold edges - put it via put_attribute",
      );
    });

    it("raises on an unknown relationship name", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(PROJECT),
            Type.atom("nope"),
            Type.bitstring("t1"),
          ),
        "Hologram.MisuseError",
        "unknown relationship :nope in MyApp.Project - known to-many relationships: :tasks",
      );
    });

    it("raises when the entity is not an entity struct", () => {
      assertBoxedError(
        () =>
          addRelationship(
            Type.bitstring("x"),
            Type.atom("tasks"),
            Type.bitstring("t1"),
          ),
        "Hologram.MisuseError",
        'add_relationship takes an entity struct, got: "x"',
      );
    });

    it("raises on an entity of another type", () => {
      assertBoxedError(
        () =>
          addRelationship(entity(PROJECT), Type.atom("tasks"), entity(USER)),
        "Hologram.MisuseError",
        "add_relationship takes a MyApp.Task for :tasks of MyApp.Project, got a MyApp.User",
      );
    });

    it("raises on an entity of another type that the model leaves out", () => {
      const target = entity(USER);

      delete globalThis.Hologram.sync.model[USER];
      Model.reset();

      assertBoxedError(
        () => addRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        "add_relationship takes a MyApp.Task for :tasks of MyApp.Project, got a MyApp.User",
      );
    });

    it("raises on an entity without an id", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(PROJECT),
            Type.atom("tasks"),
            entity(TASK, {id: null}),
          ),
        "Hologram.MisuseError",
        "add_relationship takes an entity with an id, got a MyApp.Task without one",
      );
    });

    it("raises on an entity whose id is not a string", () => {
      const target = Type.struct(TASK, [[Type.atom("id"), Type.integer(123)]]);

      assertBoxedError(
        () => addRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        `add_relationship takes an entity or an id, got: ${Interpreter.inspect(target)}`,
      );
    });

    it("raises on a struct that is not an entity", () => {
      const target = Type.struct("Date", [
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(2)],
        [Type.atom("month"), Type.integer(1)],
        [Type.atom("year"), Type.integer(2026)],
      ]);

      assertBoxedError(
        () => addRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        `add_relationship takes an entity or an id, got: ${Interpreter.inspect(target)}`,
      );
    });

    it("raises on a relationship that was not included", () => {
      const target = field(entity(PROJECT), "owner");

      assertBoxedError(
        () => addRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        `add_relationship takes an entity or an id, got: ${Interpreter.inspect(target)}`,
      );
    });

    it("raises when the target is neither an entity nor an id", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(PROJECT),
            Type.atom("tasks"),
            Type.integer(123),
          ),
        "Hologram.MisuseError",
        "add_relationship takes an entity or an id, got: 123",
      );
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          addRelationship(
            entity(ROOM),
            Type.atom("recent_messages"),
            Type.bitstring("t2"),
          ),
        "Hologram.MisuseError",
        ":recent_messages is a derived field of MyApp.Room - it's computed from its definition, so it's read-only",
      );
    });
  });

  describe("delete_relationship/3", () => {
    const edge = (name, targetId, op) =>
      Type.map([
        [
          Type.tuple([Type.atom(name), Type.bitstring(targetId)]),
          Type.atom(op),
        ],
      ]);

    it("records a delete operation for the edge", () => {
      const result = deleteRelationship(
        entity(PROJECT),
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "delete"));
    });

    it("records the id of an entity", () => {
      const result = deleteRelationship(
        entity(PROJECT),
        Type.atom("tasks"),
        entity(TASK),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "delete"));
    });

    it("records the id of an entity whose type the model leaves out", () => {
      const target = entity(TASK);

      delete globalThis.Hologram.sync.model[TASK];
      Model.reset();

      const result = deleteRelationship(
        entity(PROJECT),
        Type.atom("tasks"),
        target,
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "delete"));
    });

    it("records one operation for an entity and its id", () => {
      const result = deleteRelationship(
        addRelationship(entity(PROJECT), Type.atom("tasks"), entity(TASK)),
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "delete"));
    });

    it("replaces an add operation recorded for the same edge", () => {
      const result = deleteRelationship(
        addRelationship(
          entity(PROJECT),
          Type.atom("tasks"),
          Type.bitstring("t1"),
        ),
        Type.atom("tasks"),
        Type.bitstring("t1"),
      );

      assert.deepStrictEqual(edgeOps(result), edge("tasks", "t1", "delete"));
    });

    it("raises on an inverse of a to-many in its own stage's words", () => {
      assertBoxedError(
        () =>
          deleteRelationship(
            entity(LABEL),
            Type.atom("messages"),
            Type.bitstring("m1"),
          ),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Label - it reads the labels relationship of MyApp.Message, so record the edge on the MyApp.Message row via delete_relationship(:labels, id)",
      );
    });

    it("raises the update refusal on a name the framework sets on a job", () => {
      for (const relationships of [
        {actor: {optional: true, toMany: false, type: USER}},
        {},
      ]) {
        declareJob(relationships);

        for (const name of ["actor", "actor_id", "status"]) {
          assertBoxedError(
            () =>
              deleteRelationship(
                entity(NOTIFY),
                Type.atom(name),
                Type.bitstring("u1"),
              ),
            "Hologram.MisuseError",
            `:${name} of MyApp.Jobs.Notify is set by the framework - an update can't change it`,
          );
        }
      }
    });

    it("raises on a to-one relationship name", () => {
      assertBoxedError(
        () =>
          deleteRelationship(
            entity(PROJECT),
            Type.atom("owner"),
            Type.bitstring("u1"),
          ),
        "Hologram.MisuseError",
        ":owner is a to-one relationship in MyApp.Project - only to-many relationships hold edges - set its reference via put_attribute(:owner_id, id)",
      );
    });

    it("raises when the entity is not an entity struct", () => {
      assertBoxedError(
        () =>
          deleteRelationship(
            Type.bitstring("x"),
            Type.atom("tasks"),
            Type.bitstring("t1"),
          ),
        "Hologram.MisuseError",
        'delete_relationship takes an entity struct, got: "x"',
      );
    });

    it("raises on an entity of another type", () => {
      assertBoxedError(
        () =>
          deleteRelationship(entity(PROJECT), Type.atom("tasks"), entity(USER)),
        "Hologram.MisuseError",
        "delete_relationship takes a MyApp.Task for :tasks of MyApp.Project, got a MyApp.User",
      );
    });

    it("raises on an entity of another type that the model leaves out", () => {
      const target = entity(USER);

      delete globalThis.Hologram.sync.model[USER];
      Model.reset();

      assertBoxedError(
        () => deleteRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        "delete_relationship takes a MyApp.Task for :tasks of MyApp.Project, got a MyApp.User",
      );
    });

    it("raises on an entity without an id", () => {
      assertBoxedError(
        () =>
          deleteRelationship(
            entity(PROJECT),
            Type.atom("tasks"),
            entity(TASK, {id: null}),
          ),
        "Hologram.MisuseError",
        "delete_relationship takes an entity with an id, got a MyApp.Task without one",
      );
    });

    it("raises on an entity whose id is not a string", () => {
      const target = Type.struct(TASK, [[Type.atom("id"), Type.integer(123)]]);

      assertBoxedError(
        () => deleteRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        `delete_relationship takes an entity or an id, got: ${Interpreter.inspect(target)}`,
      );
    });

    it("raises on a struct that is not an entity", () => {
      const target = Type.struct("Date", [
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(2)],
        [Type.atom("month"), Type.integer(1)],
        [Type.atom("year"), Type.integer(2026)],
      ]);

      assertBoxedError(
        () => deleteRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        `delete_relationship takes an entity or an id, got: ${Interpreter.inspect(target)}`,
      );
    });

    it("raises on a relationship that was not included", () => {
      const target = field(entity(PROJECT), "owner");

      assertBoxedError(
        () => deleteRelationship(entity(PROJECT), Type.atom("tasks"), target),
        "Hologram.MisuseError",
        `delete_relationship takes an entity or an id, got: ${Interpreter.inspect(target)}`,
      );
    });

    it("raises when the target is neither an entity nor an id", () => {
      assertBoxedError(
        () =>
          deleteRelationship(
            entity(PROJECT),
            Type.atom("tasks"),
            Type.integer(123),
          ),
        "Hologram.MisuseError",
        "delete_relationship takes an entity or an id, got: 123",
      );
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          deleteRelationship(
            entity(ROOM),
            Type.atom("recent_messages"),
            Type.bitstring("t2"),
          ),
        "Hologram.MisuseError",
        ":recent_messages is a derived field of MyApp.Room - it's computed from its definition, so it's read-only",
      );
    });
  });

  describe("increment/3", () => {
    const item = (count = 5) => entity(ITEM, {bio: "x", count, priority: null});

    it("records a positive amount as a delta", () => {
      assert.deepStrictEqual(
        ops(increment(item(), Type.atom("count"), Type.integer(2))),
        Type.map([
          [
            Type.atom("count"),
            Type.tuple([Type.atom("increment"), Type.integer(2)]),
          ],
        ]),
      );
    });

    it("previews the result on the struct's field", () => {
      const result = increment(item(), Type.atom("count"), Type.integer(2));

      assert.deepStrictEqual(field(result, "count"), Type.integer(7));
    });

    it("previews a second move on top of the first", () => {
      const result = decrement(
        increment(item(), Type.atom("count"), Type.integer(2)),
        Type.atom("count"),
        Type.integer(1),
      );

      assert.deepStrictEqual(field(result, "count"), Type.integer(6));
    });

    it("moves down by a negative amount", () => {
      assert.deepStrictEqual(
        ops(increment(item(), Type.atom("count"), Type.integer(-2))),
        Type.map([
          [
            Type.atom("count"),
            Type.tuple([Type.atom("increment"), Type.integer(-2)]),
          ],
        ]),
      );
    });

    it("records nothing for a zero amount", () => {
      assert.deepStrictEqual(
        ops(increment(item(), Type.atom("count"), Type.integer(0))),
        Type.map([]),
      );
    });

    it("adds a second increment to the first", () => {
      const result = increment(
        increment(item(), Type.atom("count"), Type.integer(2)),
        Type.atom("count"),
        Type.integer(3),
      );

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("count"),
            Type.tuple([Type.atom("increment"), Type.integer(5)]),
          ],
        ]),
      );
    });

    it("keeps the rest of the metadata", () => {
      const result = increment(
        putAttribute(item(), predicates([["bio", Type.bitstring("y")]])),
        Type.atom("count"),
        Type.integer(1),
      );

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("bio"),
            Type.tuple([Type.atom("put"), Type.bitstring("y")]),
          ],
          [
            Type.atom("count"),
            Type.tuple([Type.atom("increment"), Type.integer(1)]),
          ],
        ]),
      );
    });

    it("folds into a put value recorded before it", () => {
      const result = increment(
        putAttribute(item(), predicates([["count", Type.integer(10)]])),
        Type.atom("count"),
        Type.integer(1),
      );

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("count"),
            Type.tuple([Type.atom("put"), Type.integer(11)]),
          ],
        ]),
      );

      assert.deepStrictEqual(field(result, "count"), Type.integer(11));
    });

    it("raises on an amount that is not an integer", () => {
      assertBoxedError(
        () => increment(item(), Type.atom("count"), Type.float(1.5)),
        "Hologram.MisuseError",
        "increment takes an integer amount, got: 1.5",
      );

      assertBoxedError(
        () => increment(item(), Type.atom("count"), Type.bitstring("1")),
        "Hologram.MisuseError",
        'increment takes an integer amount, got: "1"',
      );
    });

    it("raises on an optional integer attribute", () => {
      assertBoxedError(
        () => increment(item(), Type.atom("priority"), Type.integer(1)),
        "Hologram.MisuseError",
        ":priority in MyApp.Item is optional and can hold nil - increment moves attributes that always hold a number - declare it without optional: true, with a default",
      );
    });

    it("raises on a non-integer attribute", () => {
      assertBoxedError(
        () => increment(item(), Type.atom("bio"), Type.integer(1)),
        "Hologram.MisuseError",
        ":bio is a :string attribute of MyApp.Item - increment moves integer attributes only",
      );
    });

    it("raises on a relationship", () => {
      assertBoxedError(
        () => increment(entity(PROJECT), Type.atom("owner"), Type.integer(1)),
        "Hologram.MisuseError",
        ":owner is a relationship in MyApp.Project - increment moves integer attributes only",
      );
    });

    it("raises on a system attribute", () => {
      assertBoxedError(
        () => increment(item(), Type.atom("id"), Type.integer(1)),
        "Hologram.MisuseError",
        ":id is a system attribute of MyApp.Item - it is managed automatically and can't be moved",
      );
    });

    it("raises on an unknown name", () => {
      assertBoxedError(
        () => increment(item(), Type.atom("nope"), Type.integer(1)),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Item - known counters: :count",
      );
    });

    it("raises when the entity is not an entity struct", () => {
      assertBoxedError(
        () =>
          increment(Type.bitstring("x"), Type.atom("count"), Type.integer(1)),
        "Hologram.MisuseError",
        'increment takes an entity struct, got: "x"',
      );
    });

    it("prints a query term passed where an entity struct goes", () => {
      const term = take(task, Type.integer(10));

      assertBoxedError(
        () => increment(term, Type.atom("count"), Type.integer(1)),
        "Hologram.MisuseError",
        "increment takes an entity struct, got: %Hologram.Query{entity: MyApp.Task, take: 10}",
      );
    });

    it("raises when the struct's field holds nil", () => {
      assertBoxedError(
        () =>
          increment(
            entity(ITEM, {bio: "x", count: null, priority: null}),
            Type.atom("count"),
            Type.integer(1),
          ),
        "Hologram.MisuseError",
        ":count in MyApp.Item holds nil - a counter always holds a number, so there is nothing for increment to move - read the row first, or give the attribute a default",
      );
    });

    // Not the same refusal: reading the row is what the message above tells a caller to do, and no
    // read produces this value on this tier.
    it("raises when the counter is one the client is never shown", () => {
      assertBoxedError(
        () => increment(entity(VAULT), Type.atom("balance"), Type.integer(1)),
        "Hologram.MisuseError",
        ":balance of MyApp.Vault is server-only - a browser cannot write it, set it in a command or a job",
      );
    });

    it("raises when the put value it would fold into is not an integer", () => {
      assertBoxedError(
        () =>
          increment(
            putAttribute(item(), predicates([["count", Type.nil()]])),
            Type.atom("count"),
            Type.integer(1),
          ),
        "Hologram.MisuseError",
        ":count in MyApp.Item carries a put value that is not an integer (nil) - increment cannot move it",
      );
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          increment(entity(ROOM), Type.atom("message_count"), Type.integer(1)),
        "Hologram.MisuseError",
        ":message_count is a derived field of MyApp.Room - it's computed from its definition, so it's read-only",
      );
    });
  });

  describe("decrement/3", () => {
    const item = (count = 5) => entity(ITEM, {bio: "x", count, priority: null});

    it("records a positive amount as a negative delta", () => {
      assert.deepStrictEqual(
        ops(decrement(item(), Type.atom("count"), Type.integer(2))),
        Type.map([
          [
            Type.atom("count"),
            Type.tuple([Type.atom("increment"), Type.integer(-2)]),
          ],
        ]),
      );
    });

    it("subtracts from a recorded increment", () => {
      const result = decrement(
        increment(item(), Type.atom("count"), Type.integer(5)),
        Type.atom("count"),
        Type.integer(2),
      );

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("count"),
            Type.tuple([Type.atom("increment"), Type.integer(3)]),
          ],
        ]),
      );
    });

    it("drops a delta that nets to zero", () => {
      const result = decrement(
        increment(item(), Type.atom("count"), Type.integer(2)),
        Type.atom("count"),
        Type.integer(2),
      );

      assert.deepStrictEqual(ops(result), Type.map([]));
    });

    it("raises on an amount that is not a positive integer", () => {
      for (const [amount, spelled] of [
        [Type.integer(-1), "-1"],
        [Type.integer(0), "0"],
        [Type.float(1.5), "1.5"],
      ]) {
        assertBoxedError(
          () => decrement(item(), Type.atom("count"), amount),
          "Hologram.MisuseError",
          `decrement takes a positive integer amount, got: ${spelled}`,
        );
      }
    });

    it("raises on a non-integer attribute", () => {
      assertBoxedError(
        () => decrement(item(), Type.atom("bio"), Type.integer(1)),
        "Hologram.MisuseError",
        ":bio is a :string attribute of MyApp.Item - decrement moves integer attributes only",
      );
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          decrement(entity(ROOM), Type.atom("message_count"), Type.integer(1)),
        "Hologram.MisuseError",
        ":message_count is a derived field of MyApp.Room - it's computed from its definition, so it's read-only",
      );
    });

    it("raises when the counter is one the client is never shown", () => {
      assertBoxedError(
        () => decrement(entity(VAULT), Type.atom("balance"), Type.integer(1)),
        "Hologram.MisuseError",
        ":balance of MyApp.Vault is server-only - a browser cannot write it, set it in a command or a job",
      );
    });
  });

  // The query stages build a plain object, which Inspector converts to the struct with
  // structFromTerm().
  describe("printing a query term", () => {
    const inspectWith = (term, opts) =>
      Interpreter.inspect(
        term,
        Type.keywordList(
          Object.entries(opts).map(([name, value]) => [Type.atom(name), value]),
        ),
      );

    it("prints the struct", () => {
      const spec = Type.keywordList([[Type.atom("position"), Type.integer(3)]]);

      assert.equal(
        Interpreter.inspect(take(filter(task, spec), Type.integer(5))),
        '%Hologram.Query{entity: MyApp.Task, filter: [{:position, :"==", 3}], take: 5}',
      );
    });

    it("prints the struct of a nested query", () => {
      assert.equal(
        Interpreter.inspect(include(project, Type.atom("owner"))),
        "%Hologram.Query{entity: MyApp.Project, include: %{owner: %Hologram.Query{entity: MyApp.User}}}",
      );
    });

    it("takes nothing of the limit of what follows the query", () => {
      const query = take(
        skip(sort(count(task), Type.atom("title")), Type.integer(1)),
        Type.integer(5),
      );

      assert.equal(
        inspectWith(Type.list([query, Type.integer(1)]), {
          limit: Type.integer(4),
        }),
        "[%Hologram.Query{cardinality: :count, entity: MyApp.Task, skip: 1, ...}, 1]",
      );
    });

    it("breaks lines with the pretty option", () => {
      assert.equal(
        inspectWith(take(task, Type.integer(5)), {
          pretty: Type.boolean(true),
          width: Type.integer(20),
        }),
        "%Hologram.Query{entity: MyApp.Task,\n take: 5}",
      );
    });

    it("prints a map of every field when the structs option is false", () => {
      const customOptions = Type.keywordList([
        [Type.atom("sort_maps"), Type.boolean(true)],
      ]);

      assert.equal(
        inspectWith(take(task, Type.integer(5)), {
          custom_options: customOptions,
          structs: Type.boolean(false),
        }),
        "%{__struct__: Hologram.Query, cardinality: :set, entity: MyApp.Task, filter: [], include: %{}, skip: nil, sort: [], source: nil, take: 5, trust: false}",
      );
    });

    it("raises for a structs option that isn't a boolean", () => {
      const structs = Type.integer(1);

      assertBoxedError(
        () => inspectWith(freshTerm, {structs}),
        "BadBooleanError",
        'expected a boolean on left-side of "and", got:\n\n    1\n',
      );
    });

    it("prints JSON when the filter's entity type isn't in the model", () => {
      const term = {
        ...baseTerm("MyApp.Unknown"),
        filter: [["title", "==", "a"]],
      };

      assert.equal(Interpreter.inspect(term), JSON.stringify(term));
    });

    it("prints JSON for an object with an entity that isn't a query term", () => {
      assert.equal(
        Interpreter.inspect({entity: TASK, take: 5}),
        '{"entity":"MyApp.Task","take":5}',
      );
    });
  });

  describe("put_attribute/2", () => {
    it("accepts a map of values", () => {
      const result = putAttribute(
        entity(TASK),
        Type.map([[Type.atom("position"), Type.integer(7)]]),
      );

      assert.deepStrictEqual(field(result, "position"), Type.integer(7));

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("position"),
            Type.tuple([Type.atom("put"), Type.integer(7)]),
          ],
        ]),
      );
    });

    it("keeps the rest of the metadata", () => {
      const base = entity(TASK);

      const built = Type.mapPut(
        base,
        Type.atom("__meta__"),
        Type.mapPut(
          field(base, "__meta__"),
          Type.atom("claim"),
          Type.atom("trust"),
        ),
      );

      const result = putAttribute(
        built,
        predicates([["title", Type.bitstring("x")]]),
      );

      assert.deepStrictEqual(
        field(field(result, "__meta__"), "claim"),
        Type.atom("trust"),
      );
    });

    it("merges into the changes already recorded, the later value replacing the earlier", () => {
      const result = putAttribute(
        putAttribute(
          entity(TASK),
          predicates([
            ["done", Type.boolean(true)],
            ["title", Type.bitstring("y")],
          ]),
        ),
        predicates([["title", Type.bitstring("z")]]),
      );

      assert.deepStrictEqual(field(result, "title"), Type.bitstring("z"));

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("done"),
            Type.tuple([Type.atom("put"), Type.boolean(true)]),
          ],
          [
            Type.atom("title"),
            Type.tuple([Type.atom("put"), Type.bitstring("z")]),
          ],
        ]),
      );
    });

    it("sets a to-one reference field", () => {
      const result = putAttribute(
        entity(PROJECT),
        predicates([["owner_id", Type.bitstring("u1")]]),
      );

      assert.deepStrictEqual(field(result, "owner_id"), Type.bitstring("u1"));
    });

    it("sets the values on the struct and records them as changes", () => {
      const result = putAttribute(
        entity(TASK),
        predicates([
          ["done", Type.boolean(true)],
          ["title", Type.bitstring("y")],
        ]),
      );

      assert.deepStrictEqual(field(result, "done"), Type.boolean(true));
      assert.deepStrictEqual(field(result, "title"), Type.bitstring("y"));
    });

    it("takes the later value when one list names an attribute twice", () => {
      const result = putAttribute(
        entity(TASK),
        predicates([
          ["title", Type.bitstring("first")],
          ["title", Type.bitstring("second")],
        ]),
      );

      assert.deepStrictEqual(field(result, "title"), Type.bitstring("second"));

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("title"),
            Type.tuple([Type.atom("put"), Type.bitstring("second")]),
          ],
        ]),
      );
    });

    it("leaves the struct it was given alone", () => {
      const built = entity(TASK, {title: "Draft copy"});

      putAttribute(built, predicates([["title", Type.bitstring("Ship it")]]));

      assert.deepStrictEqual(
        field(built, "title"),
        Type.bitstring("Draft copy"),
      );
    });

    it("raises on a system attribute name", () => {
      assertBoxedError(
        () =>
          putAttribute(entity(TASK), predicates([["id", Type.bitstring("x")]])),
        "Hologram.MisuseError",
        ":id is a system attribute of MyApp.Task - it is managed automatically and can't be put",
      );
    });

    it("raises on a to-many relationship name", () => {
      assertBoxedError(
        () =>
          putAttribute(entity(PROJECT), predicates([["tasks", Type.list()]])),
        "Hologram.MisuseError",
        ":tasks is a relationship in MyApp.Project - only attributes can be put - add its edges via add_relationship",
      );
    });

    // A name an object inherits is no inverse - only the ones the model bakes are.
    it("raises on a name every object inherits as an unknown attribute", () => {
      assertBoxedError(
        () =>
          putAttribute(
            entity(CHANNEL),
            predicates([["constructor", Type.integer(1)]]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :constructor in MyApp.Channel - known attributes: :name, :owner_id",
      );
    });

    it("raises on an inverse relationship name", () => {
      assertBoxedError(
        () =>
          putAttribute(
            entity(CHANNEL),
            predicates([["messages", Type.list()]]),
          ),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Channel - only attributes can be put - it reads the channel_id reference of MyApp.Message, so write that instead",
      );
    });

    it("raises on a to-one relationship name", () => {
      assertBoxedError(
        () =>
          putAttribute(entity(PROJECT), predicates([["owner", Type.nil()]])),
        "Hologram.MisuseError",
        ":owner is a relationship in MyApp.Project - only attributes can be put - set its reference via :owner_id",
      );
    });

    it("raises on a to-one relationship the framework sets", () => {
      globalThis.Hologram.sync.model[PROJECT].frameworkFields = [
        "owner",
        "owner_id",
      ];

      Model.reset();

      assertBoxedError(
        () =>
          putAttribute(entity(PROJECT), predicates([["owner", Type.nil()]])),
        "Hologram.MisuseError",
        ":owner of MyApp.Project is set by the framework - an update can't change it",
      );
    });

    // The reference is settable here: the update is what refuses it.
    it("records a put of the reference of a relationship the framework sets", () => {
      globalThis.Hologram.sync.model[PROJECT].frameworkFields = [
        "owner",
        "owner_id",
      ];

      Model.reset();

      const result = putAttribute(
        entity(PROJECT),
        predicates([["owner_id", Type.bitstring("u1")]]),
      );

      assert.deepStrictEqual(field(result, "owner_id"), Type.bitstring("u1"));
    });

    it("raises on an unknown name", () => {
      assertBoxedError(
        () =>
          putAttribute(
            entity(PROJECT),
            predicates([["nope", Type.integer(1)]]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Project - known attributes: :name, :owner_id",
      );
    });

    it("raises the update refusal on a job's actor", () => {
      for (const relationships of [
        {actor: {optional: true, toMany: false, type: USER}},
        {},
      ]) {
        declareJob(relationships);

        assertBoxedError(
          () =>
            putAttribute(entity(NOTIFY), predicates([["actor", Type.nil()]])),
          "Hologram.MisuseError",
          ":actor of MyApp.Jobs.Notify is set by the framework - an update can't change it",
        );
      }
    });

    it("raises when the entity is not an entity struct", () => {
      assertBoxedError(
        () => putAttribute(Type.bitstring("x"), predicates([])),
        "Hologram.MisuseError",
        'put_attribute takes an entity struct, got: "x"',
      );

      assertBoxedError(
        () => putAttribute(task, predicates([])),
        "Hologram.MisuseError",
        "put_attribute takes an entity struct, got: MyApp.Task",
      );
    });

    it("prints a query term passed where an entity struct goes", () => {
      const term = take(task, Type.integer(10));

      assertBoxedError(
        () => putAttribute(term, predicates([])),
        "Hologram.MisuseError",
        "put_attribute takes an entity struct, got: %Hologram.Query{entity: MyApp.Task, take: 10}",
      );
    });

    it("raises when the values are neither a keyword list nor a map", () => {
      assertBoxedError(
        () =>
          putAttribute(
            entity(TASK),
            Type.list([Type.integer(1), Type.integer(2)]),
          ),
        "Hologram.MisuseError",
        "put_attribute takes a keyword list or a map of attribute values, got: [1, 2]",
      );
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          putAttribute(
            entity(ROOM),
            Type.list([
              Type.tuple([Type.atom("message_count"), Type.integer(3)]),
            ]),
          ),
        "Hologram.MisuseError",
        ":message_count is a derived field of MyApp.Room - it's computed from its definition, so it's read-only",
      );
    });
  });

  describe("put_attribute/3", () => {
    it("sets the value on the struct and records it as a change", () => {
      const result = putAttributeValue(
        entity(TASK),
        Type.atom("done"),
        Type.boolean(true),
      );

      assert.deepStrictEqual(field(result, "done"), Type.boolean(true));

      assert.deepStrictEqual(
        ops(result),
        Type.map([
          [
            Type.atom("done"),
            Type.tuple([Type.atom("put"), Type.boolean(true)]),
          ],
        ]),
      );
    });

    it("raises on an unknown name", () => {
      assertBoxedError(
        () =>
          putAttributeValue(entity(TASK), Type.atom("nope"), Type.integer(1)),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Task - known attributes: :done, :due_on, :position, :starts_at, :status, :title",
      );
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          putAttributeValue(
            entity(ROOM),
            Type.atom("message_count"),
            Type.integer(3),
          ),
        "Hologram.MisuseError",
        ":message_count is a derived field of MyApp.Room - it's computed from its definition, so it's read-only",
      );
    });
  });

  // The server records a claim here and the client refuses one, so these have no twin in
  // query/stage_test.exs. Trust is the SERVER's authority on either half - a write claiming it is
  // refused by the wire, and a read claiming it would ask this client's copy of the data to
  // answer past the policies that decided what it holds.
  describe("trust/1", () => {
    it("refuses an entity struct", () => {
      assertBoxedError(
        () => trust(entity(TASK)),
        "Hologram.MisuseError",
        "trust is the server's authority - a client cannot claim it",
      );
    });

    it("refuses a query", () => {
      assertBoxedError(
        () => trust(task),
        "Hologram.MisuseError",
        "trust is the server's authority - a client cannot claim it",
      );
    });

    it("refuses a query term", () => {
      assertBoxedError(
        () => trust(filter(task, predicates([["done", Type.boolean(true)]]))),
        "Hologram.MisuseError",
        "trust is the server's authority - a client cannot claim it",
      );
    });
  });

  describe("count/1", () => {
    it("marks the query as counting", () => {
      assert.deepStrictEqual(count(task), {
        ...freshTerm,
        cardinality: "count",
      });
    });

    it("composes with other stages", () => {
      const query = count(take(task, Type.integer(50)));

      assert.equal(query.cardinality, "count");
      assert.equal(query.take, 50);
    });

    it("raises when cardinality is already marked", () => {
      assertBoxedError(
        () => count(one(task)),
        "Hologram.MisuseError",
        "cardinality is already set to :one",
      );
    });
  });

  describe("filter/2", () => {
    // A path as the lowering hands it over: its names, in order, as a list of atoms.
    const path = (...names) => Type.list(names.map(Type.atom));

    const pathPredicates = (names, value) =>
      Type.list([Type.tuple([path(...names), value])]);

    const range = (first, last, step = 1) =>
      Type.map([
        [Type.atom("__struct__"), Type.alias("Range")],
        [Type.atom("first"), Type.integer(first)],
        [Type.atom("last"), Type.integer(last)],
        [Type.atom("step"), Type.integer(step)],
      ]);

    // Another attribute of the row, as a bare name on the right side of a comparison lowers to.
    const attribute = (name) =>
      Type.tuple([Type.atom("attribute"), Type.atom(name)]);

    // The browser never builds a placeholder - only the build's check of a query does, on the
    // server - so one handed over is a value like any other, and no attribute holds it.
    it("refuses a placeholder as a value no attribute holds", () => {
      const placeholder = Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Query.Placeholder")],
        [Type.atom("name"), Type.atom("chosen")],
      ]);

      assertBoxedError(
        () => filter(task, predicates([["title", placeholder]])),
        "Hologram.MisuseError",
        "%{__struct__: Hologram.Query.Placeholder, name: :chosen} is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      );
    });

    it("reads a bare value as equality", () => {
      const query = filter(
        task,
        predicates([["title", Type.bitstring("Draft")]]),
      );

      assert.deepStrictEqual(query.filter, [["title", "==", "Draft"]]);
    });

    it("reads every operator tuple", () => {
      const query = filter(
        task,
        predicates([
          ["title", Type.tuple([Type.atom("!="), Type.bitstring("Draft")])],
          ["position", Type.tuple([Type.atom(">="), Type.integer(3)])],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        ["title", "!=", "Draft"],
        ["position", ">=", 3],
      ]);
    });

    it("appends to prior predicates", () => {
      const first = filter(task, predicates([["done", Type.boolean(false)]]));
      const query = filter(
        first,
        predicates([["title", Type.bitstring("Draft")]]),
      );

      assert.deepStrictEqual(query.filter, [
        ["done", "==", false],
        ["title", "==", "Draft"],
      ]);
    });

    it("reads a bare list as membership", () => {
      const values = Type.list([Type.bitstring("a"), Type.bitstring("b")]);
      const query = filter(task, predicates([["title", values]]));

      assert.deepStrictEqual(query.filter, [["title", "in", ["a", "b"]]]);
    });

    it("reads a list of operator tuples as a conjunction", () => {
      const values = Type.list([
        Type.tuple([Type.atom(">="), Type.integer(3)]),
        Type.tuple([Type.atom("<"), Type.integer(9)]),
      ]);

      const query = filter(task, predicates([["position", values]]));

      assert.deepStrictEqual(query.filter, [
        ["position", ">=", 3],
        ["position", "<", 9],
      ]);
    });

    // A range says the same thing about an integer attribute as its two bounds do.
    it("reads a range as its two bounds", () => {
      const query = filter(task, predicates([["position", range(1, 5)]]));

      assert.deepStrictEqual(query.filter, [
        ["position", ">=", 1],
        ["position", "<=", 5],
      ]);
    });

    it("keeps a range's bounds exact past what a Number holds", () => {
      const query = filter(
        task,
        predicates([["position", range(9007199254740993n, 9007199254740995n)]]),
      );

      assert.deepStrictEqual(query.filter, [
        ["position", ">=", 9007199254740993n],
        ["position", "<=", 9007199254740995n],
      ]);
    });

    it("keeps a big filter value exact, and two neighbours apart", () => {
      const query = filter(
        filter(
          task,
          predicates([["position", Type.integer(9007199254740993n)]]),
        ),
        predicates([["position", Type.integer(9007199254740992n)]]),
      );

      assert.deepStrictEqual(query.filter, [
        ["position", "==", 9007199254740993n],
        ["position", "==", 9007199254740992n],
      ]);
    });

    it("keeps a big view bound exact", () => {
      const query = skip(
        take(task, Type.integer(9007199254740993n)),
        Type.integer(9007199254740995n),
      );

      assert.strictEqual(query.take, 9007199254740993n);
      assert.strictEqual(query.skip, 9007199254740995n);
    });

    it("reads a range given to the membership operator the same way", () => {
      const value = Type.tuple([Type.atom("in"), range(1, 5)]);
      const query = filter(task, predicates([["position", value]]));

      assert.deepStrictEqual(query.filter, [
        ["position", ">=", 1],
        ["position", "<=", 5],
      ]);
    });

    // Values leave in the spelling the rows carry, whatever they were written as.
    it("unboxes values into what the rows hold", () => {
      const date = Type.map([
        [Type.atom("__struct__"), Type.alias("Date")],
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(16)],
        [Type.atom("month"), Type.integer(8)],
        [Type.atom("year"), Type.integer(2026)],
      ]);

      const query = filter(
        task,
        predicates([
          ["due_on", Type.tuple([Type.atom(">="), date])],
          ["status", Type.atom("open")],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        ["due_on", ">=", "2026-08-16"],
        ["status", "==", "open"],
      ]);
    });

    // The declared `values:` list is the order, so a comparison reads it - `{:>, :open}` means
    // every value declared after :open.
    it("builds an ordering triple for an enum attribute", () => {
      const value = Type.tuple([Type.atom(">"), Type.atom("open")]);
      const query = filter(task, predicates([["status", value]]));

      assert.deepStrictEqual(query.filter, [["status", ">", "open"]]);
    });

    // The derived sort key is the order, so a comparison reads it the way `sort` does - a
    // bound names a position in the list the attribute sorts into.
    it("builds an ordering triple for a string attribute", () => {
      const value = Type.tuple([Type.atom(">"), Type.bitstring("a")]);
      const query = filter(task, predicates([["title", value]]));

      assert.deepStrictEqual(query.filter, [["title", ">", "a"]]);
    });

    // A time of day is orderable like the other temporal types, and leaves in the one spelling
    // the rows carry - six fractional digits whatever the value was written at.
    it("builds an ordering triple for a time attribute", () => {
      const time = Type.map([
        [Type.atom("__struct__"), Type.alias("Time")],
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("hour"), Type.integer(11)],
        [
          Type.atom("microsecond"),
          Type.tuple([Type.integer(0), Type.integer(0)]),
        ],
        [Type.atom("minute"), Type.integer(0)],
        [Type.atom("second"), Type.integer(0)],
      ]);

      const value = Type.tuple([Type.atom(">"), time]);
      const query = filter(task, predicates([["starts_at", value]]));

      assert.deepStrictEqual(query.filter, [
        ["starts_at", ">", "11:00:00.000000"],
      ]);
    });

    it("filters by the reference field of a to-one relationship", () => {
      const query = filter(
        Type.alias(PROJECT),
        predicates([["owner_id", Type.bitstring("02wLIRxqmq3AUo6vl2OW37")]]),
      );

      assert.deepStrictEqual(query.filter, [
        ["owner_id", "==", "02wLIRxqmq3AUo6vl2OW37"],
      ]);
    });

    it("reads a bare attribute operand as equality", () => {
      const query = filter(
        booking,
        predicates([["guests", attribute("capacity")]]),
      );

      assert.deepStrictEqual(query.filter, [
        ["guests", "==", {attribute: "capacity"}],
      ]);
    });

    it("reads an attribute operand under each comparison operator", () => {
      for (const operator of ["!=", "<", "<=", "==", ">", ">="]) {
        const value = Type.tuple([Type.atom(operator), attribute("capacity")]);
        const query = filter(booking, predicates([["guests", value]]));

        assert.deepStrictEqual(query.filter, [
          ["guests", operator, {attribute: "capacity"}],
        ]);
      }
    });

    it("reads an attribute operand over a date pair", () => {
      const value = Type.tuple([Type.atom("<"), attribute("check_in")]);
      const query = filter(booking, predicates([["check_out", value]]));

      assert.deepStrictEqual(query.filter, [
        ["check_out", "<", {attribute: "check_in"}],
      ]);
    });

    it("reads an attribute operand over a string pair", () => {
      const value = Type.tuple([Type.atom("<"), attribute("note")]);
      const query = filter(booking, predicates([["name", value]]));

      assert.deepStrictEqual(query.filter, [
        ["name", "<", {attribute: "note"}],
      ]);
    });

    it("reads an attribute operand over an enum pair", () => {
      const value = Type.tuple([Type.atom("<"), attribute("priority")]);
      const query = filter(booking, predicates([["level", value]]));

      assert.deepStrictEqual(query.filter, [
        ["level", "<", {attribute: "priority"}],
      ]);
    });

    it("reads an attribute operand over two reference fields", () => {
      const value = Type.tuple([Type.atom("=="), attribute("owner_id")]);
      const query = filter(booking, predicates([["assignee_id", value]]));

      assert.deepStrictEqual(query.filter, [
        ["assignee_id", "==", {attribute: "owner_id"}],
      ]);
    });

    it("reads a system attribute operand", () => {
      const value = Type.tuple([Type.atom(">"), attribute("created_at")]);
      const query = filter(booking, predicates([["updated_at", value]]));

      assert.deepStrictEqual(query.filter, [
        ["updated_at", ">", {attribute: "created_at"}],
      ]);
    });

    it("reads an integer compared with a float", () => {
      const integerFirst = Type.tuple([Type.atom("<"), attribute("rating")]);
      const floatFirst = Type.tuple([Type.atom(">"), attribute("guests")]);

      assert.deepStrictEqual(
        filter(booking, predicates([["guests", integerFirst]])).filter,
        [["guests", "<", {attribute: "rating"}]],
      );

      assert.deepStrictEqual(
        filter(booking, predicates([["rating", floatFirst]])).filter,
        [["rating", ">", {attribute: "guests"}]],
      );
    });

    it("reads a path to an attribute of the related row", () => {
      const query = filter(
        booking,
        pathPredicates(["owner", "email"], Type.bitstring("ada@example.com")),
      );

      assert.deepStrictEqual(query.filter, [
        [["owner", "email"], "==", "ada@example.com"],
      ]);
    });

    it("reads a path through two relationships", () => {
      const query = filter(
        booking,
        pathPredicates(
          ["owner", "manager", "email"],
          Type.bitstring("ada@example.com"),
        ),
      );

      assert.deepStrictEqual(query.filter, [
        [["owner", "manager", "email"], "==", "ada@example.com"],
      ]);
    });

    it("reads a path operand", () => {
      const operand = Type.tuple([
        Type.atom("attribute"),
        path("assignee", "id"),
      ]);

      const query = filter(booking, predicates([["owner_id", operand]]));

      assert.deepStrictEqual(query.filter, [
        ["owner_id", "==", {attribute: ["assignee", "id"]}],
      ]);
    });

    it("reads an ordering comparison on a path to a string attribute", () => {
      const value = Type.tuple([Type.atom(">="), Type.bitstring("m")]);
      const query = filter(booking, pathPredicates(["owner", "email"], value));

      assert.deepStrictEqual(query.filter, [[["owner", "email"], ">=", "m"]]);
    });

    it("reads a membership on a path", () => {
      const value = Type.tuple([
        Type.atom("in"),
        Type.list([Type.bitstring("a"), Type.bitstring("b")]),
      ]);

      const query = filter(booking, pathPredicates(["owner", "email"], value));

      assert.deepStrictEqual(query.filter, [
        [["owner", "email"], "in", ["a", "b"]],
      ]);
    });

    it("reads an attribute triple between two paths", () => {
      const value = Type.tuple([
        Type.atom("<"),
        Type.tuple([Type.atom("attribute"), path("owner", "starts_on")]),
      ]);

      const query = filter(
        booking,
        pathPredicates(["owner", "ends_on"], value),
      );

      assert.deepStrictEqual(query.filter, [
        [["owner", "ends_on"], "<", {attribute: ["owner", "starts_on"]}],
      ]);
    });

    it("reads an ordering comparison on a path to an enum attribute", () => {
      const value = Type.tuple([Type.atom(">="), Type.atom("medium")]);
      const query = filter(booking, pathPredicates(["owner", "level"], value));

      assert.deepStrictEqual(query.filter, [
        [["owner", "level"], ">=", "medium"],
      ]);
    });

    it("reads an ordering comparison on a path to an integer attribute", () => {
      const value = Type.tuple([Type.atom(">="), Type.integer(3)]);
      const query = filter(booking, pathPredicates(["owner", "logins"], value));

      assert.deepStrictEqual(query.filter, [[["owner", "logins"], ">=", 3]]);
    });

    it("reads a range on a path as its two bounds", () => {
      const query = filter(
        booking,
        pathPredicates(["owner", "logins"], range(1, 3)),
      );

      assert.deepStrictEqual(query.filter, [
        [["owner", "logins"], ">=", 1],
        [["owner", "logins"], "<=", 3],
      ]);
    });

    it("reads an or entry as a disjunction of its alternatives", () => {
      const value = disjunction(
        [["done", Type.boolean(true)]],
        [
          ["position", Type.tuple([Type.atom(">="), Type.integer(3)])],
          ["title", Type.bitstring("x")],
        ],
      );

      const query = filter(task, predicates([["or", value]]));

      assert.deepStrictEqual(query.filter, [
        {
          or: [
            [["done", "==", true]],
            [
              ["position", ">=", 3],
              ["title", "==", "x"],
            ],
          ],
        },
      ]);
    });

    it("nests a disjunction inside an alternative", () => {
      const inner = disjunction(
        [["position", Type.integer(1)]],
        [["position", Type.integer(2)]],
      );

      const value = disjunction(
        [
          ["done", Type.boolean(true)],
          ["or", inner],
        ],
        [["title", Type.bitstring("x")]],
      );

      const query = filter(task, predicates([["or", value]]));

      assert.deepStrictEqual(query.filter, [
        {
          or: [
            [
              ["done", "==", true],
              {or: [[["position", "==", 1]], [["position", "==", 2]]]},
            ],
            [["title", "==", "x"]],
          ],
        },
      ]);
    });

    it("raises on predicates that are not a list of name and value pairs", () => {
      assertBoxedError(
        () => filter(task, Type.integer(123)),
        "Hologram.MisuseError",
        "filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: 123",
      );
    });

    it("raises on an unknown attribute", () => {
      assertBoxedError(
        () => filter(task, predicates([["x", Type.integer(1)]])),
        "Hologram.MisuseError",
        "unknown attribute :x in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });

    // A name an object inherits is no relationship - only the ones the model bakes are.
    it("raises on a name every object inherits as an unknown attribute", () => {
      assertBoxedError(
        () => filter(task, predicates([["constructor", Type.integer(1)]])),
        "Hologram.MisuseError",
        "unknown attribute :constructor in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });

    it("raises on a path through a name every object inherits", () => {
      assertBoxedError(
        () =>
          filter(
            Type.alias(CHANNEL),
            pathPredicates(["constructor", "body"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        "unknown relationship :constructor in MyApp.Channel - known relationships: :owner",
      );
    });

    // A to-one relationship names a reference the predicate can read instead, and the message
    // says which - a to-many has none to offer.
    it("raises on a one-element list as a predicate name", () => {
      assertBoxedError(
        () => filter(booking, pathPredicates(["owner"], Type.bitstring("x"))),
        "Hologram.MisuseError",
        'filter predicates must be a list of name and value pairs - a name being an attribute or a path - got: [{[:owner], "x"}]',
      );
    });

    it("raises on a one-element list as an attribute operand", () => {
      const operand = Type.tuple([Type.atom("attribute"), path("name")]);

      assertBoxedError(
        () => filter(booking, predicates([["note", operand]])),
        "Hologram.MisuseError",
        "invalid attribute operand {:attribute, [:name]} - an attribute is named by an atom, and a path by a list of two or more atoms",
      );
    });

    it("raises on a path compared with itself", () => {
      const value = Type.tuple([
        Type.atom("<"),
        Type.tuple([Type.atom("attribute"), path("owner", "email")]),
      ]);

      assertBoxedError(
        () => filter(booking, pathPredicates(["owner", "email"], value)),
        "Hologram.MisuseError",
        "operator :< compares attribute owner.email in MyApp.Booking with itself",
      );
    });

    it("raises on a path through an inverse relationship", () => {
      assertBoxedError(
        () =>
          filter(
            Type.alias(CHANNEL),
            pathPredicates(["messages", "body"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Channel - a path in a condition goes through to-one relationships that hold their reference",
      );
    });

    it("raises on a path reaching an inverse relationship on a later hop", () => {
      assertBoxedError(
        () =>
          filter(
            Type.alias(MESSAGE),
            pathPredicates(
              ["channel", "messages", "body"],
              Type.bitstring("x"),
            ),
          ),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Channel - a path in a condition goes through to-one relationships that hold their reference",
      );
    });

    it("raises on an attribute operand reading a path through an inverse relationship", () => {
      const value = Type.tuple([
        Type.atom("=="),
        Type.tuple([Type.atom("attribute"), path("messages", "body")]),
      ]);

      assertBoxedError(
        () => filter(Type.alias(CHANNEL), predicates([["name", value]])),
        "Hologram.MisuseError",
        ":messages is an inverse relationship in MyApp.Channel - a path in a condition goes through to-one relationships that hold their reference",
      );
    });

    it("raises on a path through a single inverse", () => {
      assertBoxedError(
        () =>
          filter(
            Type.alias(CHANNEL),
            pathPredicates(["topic", "title"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        ":topic is an inverse relationship in MyApp.Channel - a path in a condition goes through to-one relationships that hold their reference",
      );
    });

    it("raises on a path through a to-many relationship", () => {
      assertBoxedError(
        () =>
          filter(
            booking,
            pathPredicates(["owner", "projects", "name"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        ":projects is a to-many relationship in MyApp.User - a path in a condition goes through to-one relationships only",
      );
    });

    it("raises on a path through an attribute", () => {
      assertBoxedError(
        () =>
          filter(
            booking,
            pathPredicates(["owner", "email", "x"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        ":email is an attribute in MyApp.User - a path goes through relationships, and only its last name is an attribute",
      );
    });

    it("raises on a path through an unknown relationship", () => {
      assertBoxedError(
        () =>
          filter(
            booking,
            pathPredicates(["boss", "email"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        "unknown relationship :boss in MyApp.Booking - known relationships: :assignee, :owner",
      );
    });

    it("raises on a path to an unknown attribute", () => {
      assertBoxedError(
        () => filter(booking, pathPredicates(["owner", "x"], Type.integer(1))),
        "Hologram.MisuseError",
        "unknown attribute :x in MyApp.User - known attributes: :active, :email, :ends_on, :id, :level, :logins, :manager_id, :starts_on",
      );
    });

    it("raises on an ordering comparison on a path to a boolean attribute", () => {
      const value = Type.tuple([Type.atom(">"), Type.boolean(true)]);

      assertBoxedError(
        () => filter(booking, pathPredicates(["owner", "active"], value)),
        "Hologram.MisuseError",
        "operator :> requires an orderable attribute - attribute owner.active in MyApp.Booking has type :boolean, and boolean, id and uuid attributes have no order to compare by",
      );
    });

    it("raises on a comparison against a value the enum a path ends at does not declare", () => {
      const value = Type.tuple([Type.atom(">="), Type.atom("urgent")]);

      assertBoxedError(
        () => filter(booking, pathPredicates(["owner", "level"], value)),
        "Hologram.MisuseError",
        ":urgent is not a value of attribute owner.level in MyApp.Booking - the values are [:low, :medium, :high]",
      );
    });

    it("raises on a path and an attribute of different types", () => {
      const operand = Type.tuple([
        Type.atom("attribute"),
        path("assignee", "email"),
      ]);

      assertBoxedError(
        () => filter(booking, predicates([["owner_id", operand]])),
        "Hologram.MisuseError",
        "operator :== compares attribute :owner_id with attribute assignee.email in MyApp.Booking, which have different types (:id and :string) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)",
      );
    });

    it("raises on a path through an unknown relationship on a later hop", () => {
      assertBoxedError(
        () =>
          filter(
            booking,
            pathPredicates(["owner", "boss", "email"], Type.bitstring("x")),
          ),
        "Hologram.MisuseError",
        "unknown relationship :boss in MyApp.User - known relationships: :manager, :projects",
      );
    });

    it("raises on a path to a relationship", () => {
      assertBoxedError(
        () => filter(booking, pathPredicates(["owner", "manager"], Type.nil())),
        "Hologram.MisuseError",
        ":manager is a relationship in MyApp.User - only attributes can be filtered - filter its reference via :manager_id",
      );
    });

    it("raises on a to-one relationship, naming its reference field", () => {
      assertBoxedError(
        () =>
          filter(Type.alias(PROJECT), predicates([["owner", Type.integer(1)]])),
        "Hologram.MisuseError",
        ":owner is a relationship in MyApp.Project - only attributes can be filtered - filter its reference via :owner_id",
      );
    });

    it("raises on an inverse relationship", () => {
      assertBoxedError(
        () =>
          filter(
            Type.alias(CHANNEL),
            predicates([["messages", Type.integer(1)]]),
          ),
        "Hologram.MisuseError",
        ":messages is a relationship in MyApp.Channel - only attributes can be filtered",
      );
    });

    it("raises on a to-many relationship", () => {
      assertBoxedError(
        () =>
          filter(Type.alias(PROJECT), predicates([["tasks", Type.integer(1)]])),
        "Hologram.MisuseError",
        ":tasks is a relationship in MyApp.Project - only attributes can be filtered",
      );
    });

    it("raises on an unknown operator", () => {
      const value = Type.tuple([Type.atom("like"), Type.bitstring("a")]);

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "unknown operator :like in the filter predicate for attribute :title - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with",
      );
    });

    it("raises on an ordering comparison over the id attribute", () => {
      const value = Type.tuple([Type.atom("<"), Type.bitstring("t1")]);

      assertBoxedError(
        () => filter(task, predicates([["id", value]])),
        "Hologram.MisuseError",
        "operator :< requires an orderable attribute - attribute :id in MyApp.Task has type :id, and boolean, id and uuid attributes have no order to compare by",
      );
    });

    it("raises on an attribute compared with itself", () => {
      const value = Type.tuple([Type.atom("<"), attribute("guests")]);

      assertBoxedError(
        () => filter(booking, predicates([["guests", value]])),
        "Hologram.MisuseError",
        "operator :< compares attribute :guests in MyApp.Booking with itself",
      );
    });

    it("raises on an attribute operand for a membership operator", () => {
      const value = Type.tuple([Type.atom("in"), attribute("capacity")]);

      assertBoxedError(
        () => filter(booking, predicates([["guests", value]])),
        "Hologram.MisuseError",
        "operator :in on attribute :guests requires a list operand, got: {:attribute, :capacity}",
      );
    });

    it("raises on an attribute pair of different types", () => {
      const value = Type.tuple([Type.atom("<"), attribute("held_at")]);

      assertBoxedError(
        () => filter(booking, predicates([["check_in", value]])),
        "Hologram.MisuseError",
        "operator :< compares attribute :check_in with attribute :held_at in MyApp.Booking, which have different types (:date and :datetime) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)",
      );
    });

    it("raises on an enum pair declaring different values", () => {
      const value = Type.tuple([Type.atom("=="), attribute("tier")]);

      assertBoxedError(
        () => filter(booking, predicates([["level", value]])),
        "Hologram.MisuseError",
        "operator :== compares attribute :level with attribute :tier in MyApp.Booking, which declare different values ([:low, :medium, :high] and [:low, :high]) - two enum attributes compare only when they declare the same values in the same order",
      );
    });

    it("raises on an ordering comparison between reference fields", () => {
      const value = Type.tuple([Type.atom("<"), attribute("owner_id")]);

      assertBoxedError(
        () => filter(booking, predicates([["assignee_id", value]])),
        "Hologram.MisuseError",
        "operator :< requires an orderable attribute - attribute :assignee_id in MyApp.Booking has type :id, and boolean, id and uuid attributes have no order to compare by",
      );
    });

    it("raises on an unknown attribute operand", () => {
      const value = Type.tuple([Type.atom("=="), attribute("x")]);

      assertBoxedError(
        () => filter(booking, predicates([["guests", value]])),
        "Hologram.MisuseError",
        "unknown attribute :x in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at",
      );
    });

    it("raises on a relationship as an attribute operand", () => {
      const value = Type.tuple([Type.atom("=="), attribute("owner")]);

      assertBoxedError(
        () => filter(booking, predicates([["assignee_id", value]])),
        "Hologram.MisuseError",
        ":owner is a relationship in MyApp.Booking - only attributes can be filtered - filter its reference via :owner_id",
      );
    });

    it("raises on a comparison against a value the enum does not declare", () => {
      const value = Type.tuple([Type.atom(">"), Type.atom("archived")]);

      assertBoxedError(
        () => filter(task, predicates([["status", value]])),
        "Hologram.MisuseError",
        ":archived is not a value of attribute :status in MyApp.Task - the values are [:open, :blocked, :done]",
      );
    });

    it("raises on a list operand for an equality operator", () => {
      const value = Type.tuple([
        Type.atom("=="),
        Type.list([Type.bitstring("a")]),
      ]);

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        'invalid operand ["a"] for operator :== on attribute :title',
      );
    });

    it("raises on a non-list operand for a membership operator", () => {
      const value = Type.tuple([Type.atom("in"), Type.bitstring("a")]);

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        'operator :in on attribute :title requires a list operand, got: "a"',
      );
    });

    it("raises on an empty membership list", () => {
      const value = Type.tuple([Type.atom("in"), Type.list([])]);

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "membership list for attribute :title must not be empty",
      );
    });

    it("raises on an empty filter list", () => {
      assertBoxedError(
        () => filter(task, predicates([["title", Type.list([])]])),
        "Hologram.MisuseError",
        "filter list for attribute :title must not be empty",
      );
    });

    it("raises on a list mixing plain values and operator tuples", () => {
      const values = Type.list([
        Type.bitstring("a"),
        Type.tuple([Type.atom(">="), Type.integer(3)]),
      ]);

      assertBoxedError(
        () => filter(task, predicates([["title", values]])),
        "Hologram.MisuseError",
        'invalid filter list ["a", {:">=", 3}] for attribute :title - use either a membership list of plain values or a list of operator tuples',
      );
    });

    it("raises on a range over a non-integer attribute", () => {
      assertBoxedError(
        () => filter(task, predicates([["title", range(1, 5)]])),
        "Hologram.MisuseError",
        "range 1..5 requires an integer attribute - attribute :title in MyApp.Task has type :string",
      );
    });

    it("raises on a stepped range", () => {
      assertBoxedError(
        () => filter(task, predicates([["position", range(0, 100, 5)]])),
        "Hologram.MisuseError",
        "stepped range 0..100//5 for attribute :position is not supported - membership ranges use step 1",
      );
    });

    it("raises on an empty range", () => {
      assertBoxedError(
        () => filter(task, predicates([["position", range(5, 1)]])),
        "Hologram.MisuseError",
        "range 5..1//1 for attribute :position is empty - it would match nothing",
      );
    });

    it("raises on a disjunction with no alternatives", () => {
      assertBoxedError(
        () => filter(task, predicates([["or", Type.list([])]])),
        "Hologram.MisuseError",
        "a disjunction takes a list of at least two predicate lists, got: []",
      );
    });

    it("raises on a disjunction with one alternative", () => {
      const value = disjunction([["done", Type.boolean(true)]]);

      assertBoxedError(
        () => filter(task, predicates([["or", value]])),
        "Hologram.MisuseError",
        "a disjunction takes a list of at least two predicate lists, got: [[done: true]]",
      );
    });

    it("raises on an alternative that is not a list of name and value pairs", () => {
      const value = Type.list([
        predicates([["done", Type.boolean(true)]]),
        Type.list([Type.integer(1)]),
      ]);

      assertBoxedError(
        () => filter(task, predicates([["or", value]])),
        "Hologram.MisuseError",
        "an alternative of a disjunction is a non-empty list of name and value pairs, got: [1]",
      );
    });

    it("raises on an empty alternative", () => {
      const value = disjunction([["done", Type.boolean(true)]], []);

      assertBoxedError(
        () => filter(task, predicates([["or", value]])),
        "Hologram.MisuseError",
        "an alternative of a disjunction is a non-empty list of name and value pairs, got: []",
      );
    });

    // The shape decides, not the name, so an or entry holding anything but predicate lists is read
    // as an attribute named or - which this entity type does not declare.
    it("raises on an or entry whose value is not a list of lists as an unknown attribute", () => {
      assertBoxedError(
        () => filter(task, predicates([["or", Type.boolean(true)]])),
        "Hologram.MisuseError",
        "unknown attribute :or in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });

    it("raises on an unknown attribute inside an alternative", () => {
      const value = disjunction(
        [["x", Type.integer(1)]],
        [["done", Type.boolean(true)]],
      );

      assertBoxedError(
        () => filter(task, predicates([["or", value]])),
        "Hologram.MisuseError",
        "unknown attribute :x in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });
  });

  // The acting user is a value only a policy condition names, so a filter refuses the actor leaf
  // user_id() lowers to wherever it sits - pinned in, since a written user_id() never lowers in a
  // filter.
  describe("filter/2 - the acting user", () => {
    const actor = Type.tuple([Type.atom("actor")]);

    const op = (operator, value) => Type.tuple([Type.atom(operator), value]);

    // The message spells the predicates as the Elixir stage inspects them.
    const assertActorRefused = (query, predicates, spelled) => {
      assertBoxedError(
        () => filter(query, predicates),
        "Hologram.MisuseError",
        `a filter can't name the acting user - only a policy condition can, got: ${spelled} - to filter by a user's id, pin a variable holding it: ^user_id`,
      );
    };

    it("raises on the actor as a value", () => {
      assertActorRefused(task, predicates([["id", actor]]), "[id: {:actor}]");
    });

    // The test stand-in for Macro.inspect_atom/3 quotes an operator's name, which the bundle's
    // transpiled function doesn't.
    it("raises on the actor under an equality operator", () => {
      assertActorRefused(
        task,
        predicates([["id", op("==", actor)]]),
        '[id: {:"==", {:actor}}]',
      );

      assertActorRefused(
        task,
        predicates([["id", op("!=", actor)]]),
        '[id: {:"!=", {:actor}}]',
      );
    });

    it("raises on the actor compared with a path", () => {
      assertActorRefused(
        booking,
        Type.list([
          Type.tuple([Type.list([Type.atom("owner"), Type.atom("id")]), actor]),
        ]),
        "[{[:owner, :id], {:actor}}]",
      );
    });

    it("raises on the actor in an alternative", () => {
      const alternatives = Type.list([
        predicates([["id", actor]]),
        predicates([["done", Type.boolean(true)]]),
      ]);

      assertActorRefused(
        task,
        predicates([["or", alternatives]]),
        "[or: [[id: {:actor}], [done: true]]]",
      );
    });

    it("raises on the actor in a quantifier's condition", () => {
      const condition = Type.tuple([
        Type.list([Type.atom("messages")]),
        predicates([["id", actor]]),
      ]);

      assertActorRefused(
        Type.alias(CHANNEL),
        predicates([["any", condition]]),
        "[any: {[:messages], [id: {:actor}]}]",
      );
    });

    // The refusal comes before the check of what the actor is compared with.
    it("raises on the actor compared with an attribute that isn't a uuid", () => {
      assertActorRefused(
        task,
        predicates([["title", actor]]),
        "[title: {:actor}]",
      );
    });

    it("raises on the actor in a membership list", () => {
      assertActorRefused(
        task,
        predicates([["id", op("in", Type.list([actor]))]]),
        "[id: {:in, [{:actor}]}]",
      );
    });

    // logged_in() never lowers in a filter, but a runtime filter can hold its leaf where a pair
    // check doesn't look.
    describe("logged_in()", () => {
      const loggedIn = Type.tuple([Type.atom("logged_in")]);

      it("raises on it in an alternative", () => {
        const alternatives = Type.list([
          Type.list([loggedIn]),
          predicates([["done", Type.boolean(true)]]),
        ]);

        assertActorRefused(
          task,
          predicates([["or", alternatives]]),
          "[or: [[{:logged_in}], [done: true]]]",
        );
      });

      it("raises on it in a quantifier's condition", () => {
        const condition = Type.tuple([
          Type.list([Type.atom("messages")]),
          Type.list([loggedIn]),
        ]);

        assertActorRefused(
          Type.alias(CHANNEL),
          predicates([["any", condition]]),
          "[any: {[:messages], [{:logged_in}]}]",
        );
      });
    });

    // The check goes into lists, improper lists and tuples. Inspected, each puts its text before
    // and after the nested value's, and the default :limit cuts the levels below it to "...".
    describe("in a value nested deeper than the JS stack allows", () => {
      const affixes = {
        improperList: ["[", " | 1]"],
        list: ["[", "]"],
        tuple: ["{", "}"],
      };

      // The levels the default :limit of 200 leaves in a value inspected on its own. The keyword
      // pair around a value takes one of them.
      const SPELLED_LEVELS = 201;

      // The innermost level left holds only the "...", so an improper list has no tail there.
      const spell = (shape, levels) => {
        const [before, after] = affixes[shape];

        return `${before.repeat(levels)}...${after.at(-1)}${after.repeat(levels - 1)}`;
      };

      // What the value is refused as, once the check finds no actor in it.
      const refusals = {
        improperList: (spelled) =>
          `invalid filter list ${spelled} for attribute :title - use either a membership list of plain values or a list of operator tuples`,
        list: (spelled) =>
          `invalid filter list ${spelled} for attribute :title - use either a membership list of plain values or a list of operator tuples`,
        tuple: (spelled) =>
          `invalid filter value ${spelled} for attribute :title`,
      };

      for (const shape of Object.keys(affixes)) {
        it(`raises on the actor at the bottom, ${shape}`, () => {
          const value = deepTermFixture(shape, {leaf: actor});

          assertActorRefused(
            task,
            predicates([["title", value]]),
            `[title: ${spell(shape, SPELLED_LEVELS - 1)}]`,
          );
        });

        it(`goes on to check the value, ${shape}`, () => {
          const value = deepTermFixture(shape);

          assertBoxedError(
            () => filter(task, predicates([["title", value]])),
            "Hologram.MisuseError",
            refusals[shape](spell(shape, SPELLED_LEVELS)),
          );
        });
      }
    });
  });

  describe("filter/2 - derived fields", () => {
    const atoms = (...names) => Type.list(names.map(Type.atom));

    const nameTerm = (name) =>
      Array.isArray(name) ? atoms(...name) : Type.atom(name);

    const outer = (levels, name) =>
      Type.tuple([Type.atom("outer"), Type.integer(levels), nameTerm(name)]);

    const pairs = (entries) =>
      Type.list(
        entries.map(([name, value]) =>
          Type.tuple([
            typeof name === "string" ||
            (Array.isArray(name) && typeof name[0] === "string")
              ? nameTerm(name)
              : name,
            value,
          ]),
        ),
      );

    const quantified = (kind, source, entries) =>
      Type.list([
        Type.tuple([Type.atom(kind), Type.tuple([source, pairs(entries)])]),
      ]);

    const attribute = (name) =>
      Type.tuple([
        Type.atom("attribute"),
        typeof name === "string" ||
        (Array.isArray(name) && typeof name[0] === "string")
          ? nameTerm(name)
          : name,
      ]);

    const op = (operator, value) => Type.tuple([Type.atom(operator), value]);

    it("compares a derived value", () => {
      const query = filter(
        room,
        pairs([["message_count", op(">", Type.integer(3))]]),
      );

      assert.deepStrictEqual(query.filter, [["message_count", ">", 3]]);
    });

    it("compares an attribute with a derived value", () => {
      const query = filter(
        post,
        pairs([["position", op("<", attribute("later_count"))]]),
      );

      assert.deepStrictEqual(query.filter, [
        ["position", "<", {attribute: "later_count"}],
      ]);
    });

    it("compares a derived value at the end of a path", () => {
      const query = filter(
        post,
        pairs([[["channel", "message_count"], op(">", Type.integer(3))]]),
      );

      assert.deepStrictEqual(query.filter, [
        [["channel", "message_count"], ">", 3],
      ]);
    });

    it("compares a derived enum by its declared values", () => {
      const query = filter(post, pairs([["tier", op(">", Type.atom("low"))]]));

      assert.deepStrictEqual(query.filter, [["tier", ">", "low"]]);
    });

    it("raises on a value a derived enum does not declare", () => {
      assertBoxedError(
        () => filter(post, pairs([["tier", op(">", Type.atom("mid"))]])),
        "Hologram.MisuseError",
        ":mid is not a value of attribute :tier in MyApp.Post - the values are [:low, :high]",
      );
    });

    // The baked model is a plain object, so a name spelled like one of Object.prototype's
    // properties must read the derived field rather than the property.
    it("raises on a value a derived enum named like a prototype property does not declare", () => {
      const derived = globalThis.Hologram.sync.model[POST].derived;
      derived.toString = derived.tier;

      assertBoxedError(
        () => filter(post, pairs([["toString", op(">", Type.atom("mid"))]])),
        "Hologram.MisuseError",
        ":mid is not a value of attribute :toString in MyApp.Post - the values are [:low, :high]",
      );
    });

    it("compares a derived string for equality", () => {
      const query = filter(
        post,
        pairs([["channel_name", Type.bitstring("general")]]),
      );

      assert.deepStrictEqual(query.filter, [["channel_name", "==", "general"]]);
    });

    it("raises on an ordering comparison of a derived string", () => {
      assertBoxedError(
        () =>
          filter(post, pairs([["channel_name", op(">", Type.bitstring("a"))]])),
        "Hologram.MisuseError",
        "operator :> requires an orderable attribute - :channel_name in MyApp.Post is a derived string, and a string compares by the sort key stored with it, which a computed string has none of",
      );
    });

    it("raises on an ordering comparison with a derived string", () => {
      assertBoxedError(
        () =>
          filter(post, pairs([["body", op(">", attribute("channel_name"))]])),
        "Hologram.MisuseError",
        "operator :> requires an orderable attribute - :channel_name in MyApp.Post is a derived string, and a string compares by the sort key stored with it, which a computed string has none of",
      );
    });

    it("raises on a search of a derived string", () => {
      assertBoxedError(
        () =>
          filter(
            post,
            pairs([["channel_name", op("contains", Type.bitstring("gen"))]]),
          ),
        "Hologram.MisuseError",
        "operator :contains requires a stored string - :channel_name in MyApp.Post is a derived string, and a search reads the forms stored with a string",
      );
    });

    it("raises on a search for a derived string", () => {
      assertBoxedError(
        () =>
          filter(
            post,
            pairs([["body", op("contains", attribute("channel_name"))]]),
          ),
        "Hologram.MisuseError",
        "operator :contains requires a stored string - :channel_name in MyApp.Post is a derived string, and a search reads the forms stored with a string",
      );
    });

    it("raises on a derived field holding one row", () => {
      assertBoxedError(
        () => filter(room, pairs([["first_message", Type.nil()]])),
        "Hologram.MisuseError",
        ":first_message is a derived field holding one row in MyApp.Room - only attributes can be filtered",
      );
    });

    it("raises on a derived field holding a set", () => {
      assertBoxedError(
        () => filter(room, pairs([["recent_messages", Type.nil()]])),
        "Hologram.MisuseError",
        ":recent_messages is a derived field holding a set of rows in MyApp.Room - only attributes can be filtered",
      );
    });

    it("raises on a path through a derived field", () => {
      assertBoxedError(
        () =>
          filter(
            room,
            pairs([[["first_message", "body"], Type.bitstring("hi")]]),
          ),
        "Hologram.MisuseError",
        ":first_message is a derived field in MyApp.Room - a path in a condition goes through to-one relationships that hold their reference",
      );
    });

    it("compares a derived value inside a quantifier's condition", () => {
      const query = filter(
        room,
        quantified("any", atoms("messages"), [
          ["later_count", op(">", Type.integer(2))],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["later_count", ">", 2]],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("compares with a derived value of the row above inside a quantifier's condition", () => {
      const query = filter(
        room,
        quantified("any", atoms("messages"), [
          ["later_count", op("<", attribute(outer(1, "message_count")))],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [
            [
              "later_count",
              "<",
              {attribute: {name: "message_count", outer: 1}},
            ],
          ],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("quantifies over a derived set", () => {
      const query = filter(
        room,
        quantified("any", atoms("recent_messages"), [
          ["body", Type.bitstring("hi")],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "==", "hi"]],
          quantifier: "any",
          source: ["recent_messages"],
        },
      ]);
    });

    it("quantifies over a derived set through a to-one", () => {
      const query = filter(
        post,
        quantified("none", atoms("channel", "recent_messages"), []),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [],
          quantifier: "none",
          source: ["channel", "recent_messages"],
        },
      ]);
    });

    it("raises on a quantifier over a derived field holding one row", () => {
      assertBoxedError(
        () => filter(room, quantified("any", atoms("first_message"), [])),
        "Hologram.MisuseError",
        ":first_message is a derived field holding one row in MyApp.Room - any, none and all ask about the rows of a set",
      );
    });

    it("raises on a quantifier over a derived value", () => {
      assertBoxedError(
        () => filter(room, quantified("any", atoms("message_count"), [])),
        "Hologram.MisuseError",
        ":message_count is a derived field holding a :integer value in MyApp.Room - any, none and all ask about the rows of a set",
      );
    });

    it("raises on a quantifier's source through a derived field", () => {
      assertBoxedError(
        () =>
          filter(
            room,
            quantified("any", atoms("first_message", "channel"), []),
          ),
        "Hologram.MisuseError",
        ":first_message is a derived field in MyApp.Room - a quantifier's source goes through relationships, with a derived set only at its end",
      );
    });
  });

  describe("filter/2 - quantifiers", () => {
    const channel = Type.alias(CHANNEL);
    const label = Type.alias(LABEL);
    const message = Type.alias(MESSAGE);
    const shelf = Type.alias(SHELF);

    const atoms = (...names) => Type.list(names.map(Type.atom));

    const nameTerm = (name) =>
      typeof name === "string" ? Type.atom(name) : name;

    const outer = (levels, name) =>
      Type.tuple([
        Type.atom("outer"),
        Type.integer(levels),
        Array.isArray(name) ? atoms(...name) : nameTerm(name),
      ]);

    const pairs = (entries) =>
      Type.list(
        entries.map(([name, value]) => Type.tuple([nameTerm(name), value])),
      );

    const quantified = (kind, source, entries) =>
      Type.tuple([Type.atom(kind), Type.tuple([source, pairs(entries)])]);

    const entry = (kind, source, entries) =>
      Type.list([quantified(kind, source, entries)]);

    const attribute = (name) =>
      Type.tuple([Type.atom("attribute"), nameTerm(name)]);

    const op = (operator, value) => Type.tuple([Type.atom(operator), value]);

    const hi = Type.bitstring("hi");

    it("quantifies over an inverse of a to-one", () => {
      const query = filter(
        channel,
        entry("any", atoms("messages"), [["body", hi]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "==", "hi"]],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("quantifies over a stored to-many", () => {
      const query = filter(
        project,
        entry("any", atoms("tasks"), [["done", Type.boolean(true)]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["done", "==", true]],
          quantifier: "any",
          source: ["tasks"],
        },
      ]);
    });

    it("quantifies over an inverse of a to-many", () => {
      const query = filter(
        label,
        entry("any", atoms("messages"), [["body", hi]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "==", "hi"]],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("quantifies with no condition, with none and with all", () => {
      const query = filter(
        channel,
        Type.list([
          quantified("any", atoms("messages"), []),
          quantified("none", atoms("messages"), [["body", hi]]),
          quantified("all", atoms("messages"), [
            ["position", op(">", Type.integer(1))],
          ]),
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {filter: [], quantifier: "any", source: ["messages"]},
        {
          filter: [["body", "==", "hi"]],
          quantifier: "none",
          source: ["messages"],
        },
        {
          filter: [["position", ">", 1]],
          quantifier: "all",
          source: ["messages"],
        },
      ]);
    });

    it("quantifies over a set reached through a to-one", () => {
      const query = filter(
        message,
        entry("any", atoms("channel", "messages"), [["body", hi]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "==", "hi"]],
          quantifier: "any",
          source: ["channel", "messages"],
        },
      ]);
    });

    it("quantifies inside a quantifier's condition, over the related row's set", () => {
      const query = filter(
        user,
        entry("any", atoms("projects"), [
          [
            "any",
            Type.tuple([atoms("tasks"), pairs([["done", Type.boolean(true)]])]),
          ],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        {
          filter: [["done", "==", true]],
          quantifier: "any",
          source: ["tasks"],
        },
      ]);
    });

    it("reads a path of the related row", () => {
      const query = filter(
        channel,
        entry("any", atoms("messages"), [
          [atoms("channel", "name"), Type.bitstring("general")],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        [["channel", "name"], "==", "general"],
      ]);
    });

    it("reads an attribute of the row above on the left", () => {
      const query = filter(
        channel,
        entry("any", atoms("messages"), [
          [outer(1, "name"), Type.bitstring("general")],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        [{name: "name", outer: 1}, "==", "general"],
      ]);
    });

    it("reads a path of the row above", () => {
      const query = filter(
        message,
        entry("any", atoms("channel", "messages"), [
          [outer(1, ["channel", "name"]), Type.bitstring("general")],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        [{name: ["channel", "name"], outer: 1}, "==", "general"],
      ]);
    });

    it("compares an attribute with the same attribute of the row above", () => {
      const query = filter(
        message,
        entry("any", atoms("channel", "messages"), [
          ["position", op(">", attribute(outer(1, "position")))],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        ["position", ">", {attribute: {name: "position", outer: 1}}],
      ]);
    });

    it("compares two enums of two rows declaring the same values", () => {
      const query = filter(
        shelf,
        entry("any", atoms("items"), [
          ["priority", op(">=", attribute(outer(1, "floor")))],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        ["priority", ">=", {attribute: {name: "floor", outer: 1}}],
      ]);
    });

    it("reads a set of the row above, counting levels by nesting inside it", () => {
      const query = filter(
        user,
        entry("any", atoms("projects"), [
          [
            "any",
            Type.tuple([
              outer(1, ["projects"]),
              pairs([[outer(2, "email"), Type.bitstring("x")]]),
            ]),
          ],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter, [
        {
          filter: [[{name: "email", outer: 2}, "==", "x"]],
          quantifier: "any",
          source: {name: ["projects"], outer: 1},
        },
      ]);
    });

    it("reads the queried row two quantifiers out", () => {
      const query = filter(
        user,
        entry("any", atoms("projects"), [
          [
            "any",
            Type.tuple([
              atoms("tasks"),
              pairs([["title", attribute(outer(2, "email"))]]),
            ]),
          ],
        ]),
      );

      assert.deepStrictEqual(query.filter[0].filter[0].filter, [
        ["title", "==", {attribute: {name: "email", outer: 2}}],
      ]);
    });

    it("takes a quantifier as an alternative of a disjunction", () => {
      const query = filter(
        channel,
        predicates([
          [
            "or",
            Type.list([
              pairs([["name", Type.bitstring("general")]]),
              Type.list([quantified("any", atoms("messages"), [])]),
            ]),
          ],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          or: [
            [["name", "==", "general"]],
            [{filter: [], quantifier: "any", source: ["messages"]}],
          ],
        },
      ]);
    });

    it("keeps an attribute named like a quantifier an attribute", () => {
      const query = filter(
        shelf,
        predicates([
          ["any", Type.boolean(true)],
          ["any", op("!=", Type.boolean(false))],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        ["any", "==", true],
        ["any", "!=", false],
      ]);
    });

    it("takes a source going through a to-many relationship", () => {
      const query = filter(
        user,
        entry("any", atoms("projects", "tasks"), [
          ["done", Type.boolean(true)],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["done", "==", true]],
          quantifier: "any",
          source: ["projects", "tasks"],
        },
      ]);
    });

    it("takes a source going through an inverse relationship holding one row", () => {
      const query = filter(
        channel,
        entry("any", atoms("topic", "channel", "messages"), [["body", hi]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "==", "hi"]],
          quantifier: "any",
          source: ["topic", "channel", "messages"],
        },
      ]);
    });

    it("takes a source through a set read on the row above", () => {
      const query = filter(
        channel,
        entry("any", atoms("messages"), [
          [
            "any",
            Type.tuple([
              outer(1, ["messages", "channel", "messages"]),
              pairs([["body", hi]]),
            ]),
          ],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [
            {
              filter: [["body", "==", "hi"]],
              quantifier: "any",
              source: {name: ["messages", "channel", "messages"], outer: 1},
            },
          ],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("takes a source going through an inverse relationship", () => {
      const query = filter(
        channel,
        entry("any", atoms("messages", "channel", "messages"), [["body", hi]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "==", "hi"]],
          quantifier: "any",
          source: ["messages", "channel", "messages"],
        },
      ]);
    });

    const refusals = [
      [
        "raises on a source ending at a to-one relationship",
        () => filter(message, entry("any", atoms("channel"), [])),
        ":channel is a to-one relationship in MyApp.Message - any, none and all ask about the rows of a to-many relationship - compare the related row through a path: channel.<attribute>",
      ],
      [
        "raises on a source ending at a single inverse",
        () => filter(channel, entry("any", atoms("topic"), [])),
        ":topic is an inverse relationship holding one row in MyApp.Channel - any, none and all ask about the rows of a to-many relationship",
      ],
      [
        "raises on a source going through an attribute",
        () => filter(message, entry("any", atoms("body", "messages"), [])),
        ":body is an attribute in MyApp.Message - a quantifier's source names relationships",
      ],
      [
        "raises on a source going through an unknown relationship",
        () => filter(message, entry("any", atoms("thread", "messages"), [])),
        "unknown relationship :thread in MyApp.Message - known relationships: :channel",
      ],
      [
        "raises on a source going through an unknown relationship, listing every relationship",
        () => filter(channel, entry("any", atoms("posts", "messages"), [])),
        "unknown relationship :posts in MyApp.Channel - known relationships: :messages, :owner, :topic",
      ],
      [
        "raises on a source naming a name every object inherits",
        () => filter(channel, entry("any", atoms("constructor"), [])),
        "unknown relationship :constructor in MyApp.Channel - known relationships: :messages, :owner, :topic",
      ],
      [
        "raises on a source naming an attribute",
        () => filter(channel, entry("any", atoms("name"), [])),
        ":name is an attribute in MyApp.Channel - a quantifier's source names relationships",
      ],
      [
        "raises on a source naming an unknown relationship",
        () => filter(channel, entry("any", atoms("posts"), [])),
        "unknown relationship :posts in MyApp.Channel - known relationships: :messages, :owner, :topic",
      ],
      [
        "raises on an empty source",
        () => filter(channel, entry("any", Type.list([]), [])),
        "a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: []",
      ],
      [
        "raises on a source holding something other than relationship names",
        () =>
          filter(
            channel,
            entry("any", Type.list([Type.bitstring("messages")]), []),
          ),
        'a quantifier\'s source is a list of relationship names, or {:outer, levels, list}, got: ["messages"]',
      ],
      [
        "raises on a source the related row does not declare, naming the related type",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              ["any", Type.tuple([atoms("topic"), Type.list([])])],
            ]),
          ),
        "unknown relationship :topic in MyApp.Message - known relationships: :channel",
      ],
      [
        "raises on all with no condition",
        () => filter(channel, entry("all", atoms("messages"), [])),
        "all takes a condition - all over no condition says nothing, got: {[:messages], []}",
      ],
      [
        "raises on a condition that is not a list of name and value pairs",
        () =>
          filter(
            channel,
            Type.list([
              Type.tuple([
                Type.atom("any"),
                Type.tuple([atoms("messages"), atoms("body")]),
              ]),
            ]),
          ),
        "a quantifier's condition is a list of name and value pairs, got: [:body]",
      ],
      [
        "raises on an unknown attribute of the related row",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [["title", Type.bitstring("x")]]),
          ),
        "unknown attribute :title in MyApp.Message - known attributes: :body, :channel_id, :id, :position",
      ],
      [
        "raises on an attribute of the related row compared with itself",
        () =>
          filter(
            message,
            entry("any", atoms("channel", "messages"), [
              ["body", attribute("body")],
            ]),
          ),
        "operator :== compares attribute :body in MyApp.Message with itself",
      ],
      [
        "raises on an attribute of the row above compared with itself",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              [outer(1, "name"), attribute(outer(1, "name"))],
            ]),
          ),
        "operator :== compares attribute :name in MyApp.Channel with itself",
      ],
      [
        "raises on attributes of two rows having different types",
        () =>
          filter(
            shelf,
            entry("any", atoms("items"), [
              ["priority", attribute(outer(1, "any"))],
            ]),
          ),
        "operator :== compares attribute :priority in MyApp.Gadget with attribute :any in MyApp.Shelf, which have different types (:enum and :boolean) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)",
      ],
      [
        "raises on enums of two rows declaring different values",
        () =>
          filter(
            shelf,
            entry("any", atoms("items"), [
              ["priority", op(">=", attribute(outer(1, "tier")))],
            ]),
          ),
        "operator :>= compares attribute :priority in MyApp.Gadget with attribute :tier in MyApp.Shelf, which declare different values ([:low, :medium, :high] and [:low, :high]) - two enum attributes compare only when they declare the same values in the same order",
      ],
      [
        "raises on an unknown attribute of the row above",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              [outer(1, "title"), Type.bitstring("x")],
            ]),
          ),
        "unknown attribute :title in MyApp.Channel - known attributes: :id, :name, :owner_id",
      ],
      [
        "raises on a name of a row above outside any quantifier",
        () =>
          filter(
            channel,
            Type.list([Type.tuple([outer(1, "name"), Type.bitstring("x")])]),
          ),
        "{:outer, 1, :name} names no row above the condition it stands in, which has no row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
      ],
      [
        "raises on a name of a row above reaching past the queried row",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              [outer(2, "name"), Type.bitstring("x")],
            ]),
          ),
        "{:outer, 2, :name} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
      ],
      [
        "raises on a key naming a row zero levels out",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              [outer(0, "name"), Type.bitstring("x")],
            ]),
          ),
        "{:outer, 0, :name} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
      ],
      [
        "raises on a name of a row zero levels out",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              ["body", attribute(outer(0, "name"))],
            ]),
          ),
        "{:outer, 0, :name} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
      ],
      [
        "raises on a malformed attribute operand of a row above, quoting it as written",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              [
                "body",
                attribute(
                  Type.tuple([
                    Type.atom("outer"),
                    Type.integer(1),
                    Type.bitstring("name"),
                  ]),
                ),
              ],
            ]),
          ),
        'invalid attribute operand {:attribute, {:outer, 1, "name"}} - an attribute is named by an atom, and a path by a list of two or more atoms',
      ],
      [
        "raises on a source of a row above reaching past the queried row",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              ["any", Type.tuple([outer(2, ["messages"]), Type.list([])])],
            ]),
          ),
        "{:outer, 2, [:messages]} names no row above the condition it stands in, which has 1 row above it - {:outer, levels, name} reads the row levels quantifiers out, from 1 up to the outermost row",
      ],
      [
        "raises on a source of a row above naming no relationship",
        () =>
          filter(
            channel,
            entry("any", atoms("messages"), [
              ["any", Type.tuple([outer(1, []), Type.list([])])],
            ]),
          ),
        "a quantifier's source is a list of relationship names, or {:outer, levels, list}, got: {:outer, 1, []}",
      ],
    ];

    for (const [name, call, message] of refusals) {
      it(name, () => {
        assertBoxedError(call, "Hologram.MisuseError", message);
      });
    }
  });

  describe("filter/2 - searches", () => {
    const path = (...names) => Type.list(names.map(Type.atom));

    const attribute = (name) => Type.tuple([Type.atom("attribute"), name]);

    const search = (operator, operand) =>
      Type.tuple([Type.atom(operator), operand]);

    const searchWith = (operator, operand, opts) =>
      Type.tuple([Type.atom(operator), operand, opts]);

    const mode = (name) =>
      Type.keywordList([[Type.atom("mode"), Type.atom(name)]]);

    it("builds a search triple", () => {
      const query = filter(
        task,
        predicates([["title", search("starts_with", Type.bitstring("ab"))]]),
      );

      assert.deepStrictEqual(query.filter, [["title", "starts_with", "ab"]]);
    });

    it("builds a search triple for a path", () => {
      const query = filter(
        project,
        Type.list([
          Type.tuple([
            path("owner", "email"),
            search("contains", Type.bitstring("ab")),
          ]),
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        [["owner", "email"], "contains", "ab"],
      ]);
    });

    it("builds a search triple inside a quantifier, searching for a row above's attribute", () => {
      const outerName = Type.tuple([
        Type.atom("outer"),
        Type.integer(1),
        Type.atom("name"),
      ]);

      const condition = predicates([
        ["body", search("contains", attribute(outerName))],
      ]);

      const value = Type.tuple([Type.list([Type.atom("messages")]), condition]);

      const query = filter(
        Type.alias(CHANNEL),
        Type.list([Type.tuple([Type.atom("any"), value])]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [["body", "contains", {attribute: {name: "name", outer: 1}}]],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("builds a search triple searching for another string attribute", () => {
      const query = filter(
        project,
        predicates([
          ["name", search("contains", attribute(path("owner", "email")))],
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        ["name", "contains", {attribute: ["owner", "email"]}],
      ]);
    });

    it("builds a search triple under each search operator and mode", () => {
      const term = Type.bitstring("ab");

      const filterOf = (value) =>
        filter(task, predicates([["title", value]])).filter;

      for (const [operator, exactOperator] of [
        ["contains", "contains_exact"],
        ["starts_with", "starts_with_exact"],
      ]) {
        assert.deepStrictEqual(filterOf(search(operator, term)), [
          ["title", operator, "ab"],
        ]);

        assert.deepStrictEqual(
          filterOf(searchWith(operator, term, mode("loose"))),
          [["title", operator, "ab"]],
        );

        assert.deepStrictEqual(
          filterOf(searchWith(operator, term, mode("exact"))),
          [["title", exactOperator, "ab"]],
        );
      }
    });

    it("builds an exact search triple for a path", () => {
      const query = filter(
        project,
        Type.list([
          Type.tuple([
            path("owner", "email"),
            searchWith("contains", Type.bitstring("ab"), mode("exact")),
          ]),
        ]),
      );

      assert.deepStrictEqual(query.filter, [
        [["owner", "email"], "contains_exact", "ab"],
      ]);
    });

    it("builds an exact search triple inside a quantifier, searching for a row above's attribute", () => {
      const outerName = Type.tuple([
        Type.atom("outer"),
        Type.integer(1),
        Type.atom("name"),
      ]);

      const condition = predicates([
        ["body", searchWith("contains", attribute(outerName), mode("exact"))],
      ]);

      const query = filter(
        Type.alias(CHANNEL),
        predicates([["any", Type.tuple([path("messages"), condition])]]),
      );

      assert.deepStrictEqual(query.filter, [
        {
          filter: [
            ["body", "contains_exact", {attribute: {name: "name", outer: 1}}],
          ],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("builds an exact search triple searching for another string attribute", () => {
      const value = searchWith(
        "contains",
        attribute(path("owner", "email")),
        mode("exact"),
      );

      const query = filter(project, predicates([["name", value]]));

      assert.deepStrictEqual(query.filter, [
        ["name", "contains_exact", {attribute: ["owner", "email"]}],
      ]);
    });

    it("builds search triples from a list of operator tuples, each in its mode", () => {
      const value = Type.list([
        searchWith("starts_with", Type.bitstring("ab"), mode("exact")),
        searchWith("contains", Type.bitstring("cd"), mode("loose")),
        Type.tuple([Type.atom("!="), Type.bitstring("abcd")]),
      ]);

      const query = filter(task, predicates([["title", value]]));

      assert.deepStrictEqual(query.filter, [
        ["title", "starts_with_exact", "ab"],
        ["title", "contains", "cd"],
        ["title", "!=", "abcd"],
      ]);
    });

    it("raises on options a search doesn't take", () => {
      const modeAtom = Type.atom("mode");
      const caseAtom = Type.atom("case");
      const exact = Type.atom("exact");

      const refused = [
        [Type.list(), "[]"],
        [mode("fuzzy"), "[mode: :fuzzy]"],
        [Type.keywordList([[caseAtom, exact]]), "[case: :exact]"],
        [
          Type.keywordList([
            [modeAtom, exact],
            [caseAtom, exact],
          ]),
          "[mode: :exact, case: :exact]",
        ],
        [
          Type.keywordList([
            [modeAtom, exact],
            [modeAtom, exact],
          ]),
          "[mode: :exact, mode: :exact]",
        ],
        [exact, ":exact"],
        [Type.map([[modeAtom, exact]]), "%{mode: :exact}"],
      ];

      for (const [opts, spelled] of refused) {
        const value = searchWith("starts_with", Type.bitstring("ab"), opts);

        const list = Type.list([
          value,
          search("contains", Type.bitstring("cd")),
        ]);

        for (const refusedValue of [value, list]) {
          assertBoxedError(
            () => filter(task, predicates([["title", refusedValue]])),
            "Hologram.MisuseError",
            `operator :starts_with on attribute :title takes one option, mode: :loose (the default) or mode: :exact, got: ${spelled}`,
          );
        }
      }
    });

    it("raises on options a search doesn't take before the attribute's type and the term", () => {
      for (const operand of [Type.nil(), attribute(Type.atom("x"))]) {
        const value = searchWith("contains", operand, Type.list());

        assertBoxedError(
          () => filter(task, predicates([["position", value]])),
          "Hologram.MisuseError",
          "operator :contains on attribute :position takes one option, mode: :loose (the default) or mode: :exact, got: []",
        );
      }
    });

    it("raises on an unknown attribute before options a search doesn't take", () => {
      const value = searchWith("contains", Type.bitstring("ab"), Type.list());

      assertBoxedError(
        () => filter(Type.alias(CHANNEL), predicates([["x", value]])),
        "Hologram.MisuseError",
        "unknown attribute :x in MyApp.Channel - known attributes: :id, :name, :owner_id",
      );
    });

    // The test stand-in for Macro.inspect_atom/3 quotes an operator's name, which the bundle's
    // transpiled function doesn't.
    it("raises on options of an operator that takes none", () => {
      const value = searchWith("==", Type.bitstring("ab"), mode("exact"));

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        'invalid filter value {:"==", "ab", [mode: :exact]} for attribute :title',
      );
    });

    it("raises on an operator a triple holds for an exact search", () => {
      for (const operator of ["contains_exact", "starts_with_exact"]) {
        const value = search(operator, Type.bitstring("ab"));

        assertBoxedError(
          () => filter(task, predicates([["title", value]])),
          "Hologram.MisuseError",
          `unknown operator :${operator} in the filter predicate for attribute :title - supported operators: :!=, :<, :<=, :==, :>, :>=, :contains, :in, :not_in, :starts_with`,
        );
      }
    });

    it("names the operator as written when it refuses an exact search's term", () => {
      const value = searchWith("starts_with", Type.nil(), mode("exact"));

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "invalid operand nil for operator :starts_with on attribute :title - a search term is a string",
      );
    });

    it("names the operator as written when it refuses an exact search on an attribute that is not a string", () => {
      for (const operand of [
        Type.bitstring("1"),
        attribute(Type.atom("title")),
      ]) {
        const value = searchWith("contains", operand, mode("exact"));

        assertBoxedError(
          () => filter(task, predicates([["position", value]])),
          "Hologram.MisuseError",
          "operator :contains requires a string attribute - attribute :position in MyApp.Task has type :integer",
        );
      }
    });

    it("names the operator as written when it refuses an exact search for the attribute itself", () => {
      const value = searchWith(
        "starts_with",
        attribute(Type.atom("title")),
        mode("exact"),
      );

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "operator :starts_with compares attribute :title in MyApp.Task with itself",
      );
    });

    it("builds a search triple with an empty term", () => {
      const query = filter(
        task,
        predicates([["title", search("contains", Type.bitstring(""))]]),
      );

      assert.deepStrictEqual(query.filter, [["title", "contains", ""]]);
    });

    it("raises on a list as a search term", () => {
      const value = search("contains", Type.list([Type.bitstring("ab")]));

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        'invalid operand ["ab"] for operator :contains on attribute :title - a search term is a string',
      );
    });

    it("raises on a nil search term", () => {
      const value = search("starts_with", Type.nil());

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "invalid operand nil for operator :starts_with on attribute :title - a search term is a string",
      );
    });

    it("raises on a range as a search term", () => {
      const range = Type.map([
        [Type.atom("__struct__"), Type.alias("Range")],
        [Type.atom("first"), Type.integer(1)],
        [Type.atom("last"), Type.integer(2)],
        [Type.atom("step"), Type.integer(1)],
      ]);

      assertBoxedError(
        () => filter(task, predicates([["title", search("contains", range)]])),
        "Hologram.MisuseError",
        "invalid operand 1..2 for operator :contains on attribute :title - a search term is a string",
      );
    });

    it("raises on a search for an attribute of another type", () => {
      const value = search("contains", attribute(Type.atom("position")));

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "operator :contains compares attribute :title with attribute :position in MyApp.Task, which have different types (:string and :integer) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)",
      );
    });

    it("raises on a search for the attribute itself", () => {
      const value = search("starts_with", attribute(Type.atom("title")));

      assertBoxedError(
        () => filter(task, predicates([["title", value]])),
        "Hologram.MisuseError",
        "operator :starts_with compares attribute :title in MyApp.Task with itself",
      );
    });

    it("raises on a search on an attribute that is not a string", () => {
      const value = search("starts_with", Type.bitstring("1"));

      assertBoxedError(
        () => filter(task, predicates([["position", value]])),
        "Hologram.MisuseError",
        "operator :starts_with requires a string attribute - attribute :position in MyApp.Task has type :integer",
      );
    });

    it("raises on a tuple as a search term", () => {
      const tuple = Type.tuple([Type.atom("a"), Type.atom("b")]);

      assertBoxedError(
        () =>
          filter(task, predicates([["title", search("starts_with", tuple)]])),
        "Hologram.MisuseError",
        "invalid operand {:a, :b} for operator :starts_with on attribute :title - a search term is a string",
      );
    });

    it("raises on a search term holding a NUL", () => {
      const term = Type.bitstring("a\u0000b");

      assertBoxedError(
        () => filter(task, predicates([["title", search("contains", term)]])),
        "Hologram.MisuseError",
        "invalid operand <<97, 0, 98>> for operator :contains on attribute :title - a search term can't hold a NUL byte",
      );
    });

    it("raises on a search term that isn't valid UTF-8", () => {
      const term = Bitstring.fromBytes([255]);

      assertBoxedError(
        () => filter(task, predicates([["title", search("contains", term)]])),
        "Hologram.MisuseError",
        "invalid operand <<255>> for operator :contains on attribute :title - a search term is a string",
      );
    });
  });

  describe("filter/2 - value types", () => {
    const ID_VALUES =
      'an entity id, 22 base62 characters like "02wLIRxqmq3AUo6vl2OW37"';

    const UUID_VALUES =
      'a UUID string in lowercase, like "018f0000-0000-7000-8000-000000000001"';

    const date = Type.map([
      [Type.atom("__struct__"), Type.alias("Date")],
      [Type.atom("calendar"), Type.alias("Calendar.ISO")],
      [Type.atom("day"), Type.integer(1)],
      [Type.atom("month"), Type.integer(1)],
      [Type.atom("year"), Type.integer(2026)],
    ]);

    const range = (first, last) =>
      Type.map([
        [Type.atom("__struct__"), Type.alias("Range")],
        [Type.atom("first"), Type.integer(first)],
        [Type.atom("last"), Type.integer(last)],
        [Type.atom("step"), Type.integer(1)],
      ]);

    const tuple = (operator, operand) =>
      Type.tuple([Type.atom(operator), operand]);

    // Each row: what it refuses, the entity type, the name, the value and the message - the
    // server's cases, in its order.
    const refusals = [
      [
        "a value that isn't a string for a string attribute",
        TASK,
        "title",
        Type.integer(5),
        "5 is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "a binary that isn't valid UTF-8 for a string attribute",
        TASK,
        "title",
        Bitstring.fromBytes([255]),
        "<<255>> is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "a string holding a NUL for a string attribute",
        TASK,
        "title",
        Type.bitstring("a\u0000b"),
        "<<97, 0, 98>> is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "a date no date column holds for a date attribute",
        TASK,
        "due_on",
        Type.map([
          [Type.atom("__struct__"), Type.alias("Date")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(1)],
          [Type.atom("month"), Type.integer(1)],
          [Type.atom("year"), Type.integer(-5000)],
        ]),
        "%{__struct__: Date, calendar: Calendar.ISO, day: 1, month: 1, year: -5000} is not a value of attribute :due_on in MyApp.Task - the attribute has type :date, which takes an ISO Date from -4713-11-24 to 5874897-12-31",
      ],
      ...[Infinity, -Infinity, NaN].map((number) => [
        `${number} for a float attribute`,
        BOOKING,
        "rating",
        Type.float(number),
        `${number} is not a value of attribute :rating in MyApp.Booking - the attribute has type :float, which takes a float, or an integer that fits in 64 bits`,
      ]),
      [
        "a value that isn't a boolean for a boolean attribute",
        TASK,
        "done",
        Type.bitstring("yes"),
        '"yes" is not a value of attribute :done in MyApp.Task - the attribute has type :boolean, which takes true or false',
      ],
      [
        "a value that isn't an integer for an integer attribute",
        TASK,
        "position",
        Type.bitstring("3"),
        '"3" is not a value of attribute :position in MyApp.Task - the attribute has type :integer, which takes an integer that fits in 64 bits',
      ],
      [
        "an integer past 64 bits for an integer attribute",
        TASK,
        "position",
        Type.integer(9223372036854775808n),
        "9223372036854775808 is not a value of attribute :position in MyApp.Task - the attribute has type :integer, which takes an integer that fits in 64 bits",
      ],
      [
        "a value that isn't a number for a float attribute",
        BOOKING,
        "rating",
        Type.bitstring("1.5"),
        '"1.5" is not a value of attribute :rating in MyApp.Booking - the attribute has type :float, which takes a float, or an integer that fits in 64 bits',
      ],
      [
        "an integer past 64 bits for a float attribute",
        BOOKING,
        "rating",
        Type.integer(9223372036854775808n),
        "9223372036854775808 is not a value of attribute :rating in MyApp.Booking - the attribute has type :float, which takes a float, or an integer that fits in 64 bits",
      ],
      [
        "a value that isn't a date for a date attribute",
        TASK,
        "due_on",
        Type.bitstring("2026-01-01"),
        '"2026-01-01" is not a value of attribute :due_on in MyApp.Task - the attribute has type :date, which takes an ISO Date from -4713-11-24 to 5874897-12-31',
      ],
      [
        "a value that isn't a datetime for a datetime attribute",
        TASK,
        "created_at",
        date,
        // The browser's inspect spells a struct as a map, where the server's prints ~D[2026-01-01].
        "%{__struct__: Date, calendar: Calendar.ISO, day: 1, month: 1, year: 2026} is not a value of attribute :created_at in MyApp.Task - the attribute has type :datetime, which takes an ISO DateTime from -4713-11-24T00:00:00Z to 9999-12-31T23:59:59.999999Z",
      ],
      [
        "a value that isn't a time for a time attribute",
        TASK,
        "starts_at",
        Type.bitstring("09:00"),
        '"09:00" is not a value of attribute :starts_at in MyApp.Task - the attribute has type :time, which takes an ISO Time',
      ],
      [
        "a value that isn't an id for a reference field",
        BOOKING,
        "owner_id",
        Type.integer(5),
        `5 is not a value of attribute :owner_id in MyApp.Booking - the attribute has type :id, which takes ${ID_VALUES}`,
      ],
      [
        "the 36-character form of an entity id",
        TASK,
        "id",
        Type.bitstring("018f0000-0000-7000-8000-000000000001"),
        `"018f0000-0000-7000-8000-000000000001" is not a value of attribute :id in MyApp.Task - the attribute has type :id, which takes ${ID_VALUES}`,
      ],
      [
        "an id followed by a newline",
        TASK,
        "id",
        Type.bitstring("02wLIRxqmq3AUo6vl2OW37\n"),
        `"02wLIRxqmq3AUo6vl2OW37\\n" is not a value of attribute :id in MyApp.Task - the attribute has type :id, which takes ${ID_VALUES}`,
      ],
      [
        "an id past the largest 128-bit number",
        TASK,
        "id",
        Type.bitstring("7n42DGM5Tflk9n8mt7Fhc8"),
        `"7n42DGM5Tflk9n8mt7Fhc8" is not a value of attribute :id in MyApp.Task - the attribute has type :id, which takes ${ID_VALUES}`,
      ],
      [
        "an uppercase uuid",
        BOOKING,
        "external_ref",
        Type.bitstring("018F0000-0000-7000-8000-000000000001"),
        `"018F0000-0000-7000-8000-000000000001" is not a value of attribute :external_ref in MyApp.Booking - the attribute has type :uuid, which takes ${UUID_VALUES}`,
      ],
      [
        "a uuid without hyphens",
        BOOKING,
        "external_ref",
        Type.bitstring("018f0000000070008000000000000001"),
        `"018f0000000070008000000000000001" is not a value of attribute :external_ref in MyApp.Booking - the attribute has type :uuid, which takes ${UUID_VALUES}`,
      ],
      [
        "an undeclared value for an enum attribute",
        TASK,
        "status",
        Type.atom("z"),
        ":z is not a value of attribute :status in MyApp.Task - the values are [:open, :blocked, :done]",
      ],
      [
        "a plain atom spelled like a module an enum declares",
        ORDER,
        "state",
        Type.atom("Status.Done"),
        ':"Status.Done" is not a value of attribute :state in MyApp.Order - the values are [:open, Status.Done]',
      ],
      [
        "a value that doesn't fit a derived field's type",
        ROOM,
        "message_count",
        Type.bitstring("3"),
        '"3" is not a value of attribute :message_count in MyApp.Room - the attribute has type :integer, which takes an integer that fits in 64 bits',
      ],
      [
        "a value that doesn't fit the attribute a path ends at",
        BOOKING,
        Type.list([Type.atom("owner"), Type.atom("ends_on")]),
        Type.bitstring("2026-01-01"),
        '"2026-01-01" is not a value of attribute owner.ends_on in MyApp.Booking - the attribute has type :date, which takes an ISO Date from -4713-11-24 to 5874897-12-31',
      ],
      [
        "a mistyped value in an equality operator tuple",
        TASK,
        "title",
        tuple("!=", Type.integer(5)),
        "5 is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "a mistyped value in an ordering operator tuple",
        TASK,
        "position",
        tuple(">", Type.bitstring("3")),
        '"3" is not a value of attribute :position in MyApp.Task - the attribute has type :integer, which takes an integer that fits in 64 bits',
      ],
      [
        "a mistyped element of a membership list",
        TASK,
        "title",
        Type.list([Type.bitstring("a"), Type.integer(5)]),
        "5 is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "a mistyped element of an :in operand",
        TASK,
        "title",
        tuple("in", Type.list([Type.bitstring("a"), Type.integer(5)])),
        "5 is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "a mistyped element of a :not_in operand",
        TASK,
        "title",
        tuple("not_in", Type.list([Type.bitstring("a"), Type.integer(5)])),
        "5 is not a value of attribute :title in MyApp.Task - the attribute has type :string, which takes a UTF-8 string with no NUL byte",
      ],
      [
        "an undeclared enum value in a membership list",
        TASK,
        "status",
        Type.list([Type.atom("open"), Type.atom("z")]),
        ":z is not a value of attribute :status in MyApp.Task - the values are [:open, :blocked, :done]",
      ],
      [
        "a range bound past 64 bits",
        TASK,
        "position",
        range(1, 9223372036854775808n),
        "9223372036854775808 is not a value of attribute :position in MyApp.Task - the attribute has type :integer, which takes an integer that fits in 64 bits",
      ],
    ];

    refusals.forEach(([what, entityType, name, value, message]) => {
      it(`refuses ${what}`, () => {
        const key = typeof name === "string" ? Type.atom(name) : name;
        const predicateList = Type.list([Type.tuple([key, value])]);

        assertBoxedError(
          () => filter(Type.alias(entityType), predicateList),
          "Hologram.MisuseError",
          message,
        );
      });
    });

    it("accepts nil as an equality value", () => {
      const query = filter(task, predicates([["title", Type.nil()]]));

      assert.deepStrictEqual(query.filter, [["title", "==", null]]);
    });

    it("accepts nil in a membership list", () => {
      const values = Type.list([Type.bitstring("a"), Type.nil()]);
      const query = filter(task, predicates([["title", values]]));

      assert.deepStrictEqual(query.filter, [["title", "in", ["a", null]]]);
    });

    it("accepts a module an enum declares", () => {
      const query = filter(
        Type.alias(ORDER),
        predicates([["state", Type.alias("Status.Done")]]),
      );

      assert.deepStrictEqual(query.filter, [["state", "==", "Status.Done"]]);
    });

    it("accepts an integer for a float attribute", () => {
      const query = filter(
        booking,
        predicates([["rating", tuple(">", Type.integer(0))]]),
      );

      assert.deepStrictEqual(query.filter, [["rating", ">", 0]]);
    });
  });

  describe("filter/3", () => {
    const fix = "a value from the surrounding code is pinned: ^search";

    const attribute = (name) => Type.tuple([Type.atom("attribute"), name]);

    const op = (operator, value) => Type.tuple([Type.atom(operator), value]);

    const outer = (levels, name) =>
      Type.tuple([Type.atom("outer"), Type.integer(levels), Type.atom(name)]);

    const path = (...names) => Type.list(names.map(Type.atom));

    const quantified = (source, name, value) =>
      Type.list([
        Type.tuple([
          Type.atom("any"),
          Type.tuple([path(source), predicates([[name, value]])]),
        ]),
      ]);

    const search = Type.atom("search");

    it("builds the term filter/2 builds", () => {
      const filterPredicates = predicates([
        ["guests", op(">", Type.integer(1))],
      ]);

      assert.deepStrictEqual(
        filterHinted(
          booking,
          filterPredicates,
          hints(["key", 0, Type.atom("guests"), fix]),
        ),
        filter(booking, filterPredicates),
      );
    });

    it("names the fix a hint gives when it refuses an unknown attribute on the right side", () => {
      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["guests", op("==", attribute(search))]]),
            hints(["operand", 0, search, fix]),
          ),
        "Hologram.MisuseError",
        `unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses an unknown attribute on the left side", () => {
      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["search", op("==", attribute(Type.atom("name")))]]),
            hints(["key", 0, search, fix]),
          ),
        "Hologram.MisuseError",
        `unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses a relationship", () => {
      const owner = Type.atom("owner");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["assignee_id", op("==", attribute(owner))]]),
            hints(["operand", 0, owner, fix]),
          ),
        "Hologram.MisuseError",
        `:owner is a relationship in MyApp.Booking - only attributes can be filtered - filter its reference via :owner_id - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses a path's first relationship", () => {
      const bossId = path("boss", "id");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["assignee_id", op("==", attribute(bossId))]]),
            hints(["operand", 0, bossId, fix]),
          ),
        "Hologram.MisuseError",
        `unknown relationship :boss in MyApp.Booking - known relationships: :assignee, :owner - ${fix}`,
      );
    });

    it("names the fix a hint gives inside a quantifier, at the hint's depth", () => {
      const outerSearch = outer(1, "search");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified("messages", "body", op("==", attribute(outerSearch))),
            hints(["operand", 1, outerSearch, fix]),
          ),
        "Hologram.MisuseError",
        `unknown attribute :search in MyApp.Channel - known attributes: :id, :name, :owner_id - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses an unknown attribute in a disjunction", () => {
      const alternatives = Type.list([
        predicates([["guests", op("==", attribute(search))]]),
        predicates([["guests", Type.integer(1)]]),
      ]);

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["or", alternatives]]),
            hints(["operand", 0, search, fix]),
          ),
        "Hologram.MisuseError",
        `unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses a to-many relationship", () => {
      const tasks = Type.atom("tasks");

      assertBoxedError(
        () =>
          filterHinted(
            project,
            predicates([["name", op("==", attribute(tasks))]]),
            hints(["operand", 0, tasks, fix]),
          ),
        "Hologram.MisuseError",
        `:tasks is a relationship in MyApp.Project - only attributes can be filtered - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses the first relationship of a path on the left side", () => {
      const bossId = path("boss", "id");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            Type.list([
              Type.tuple([bossId, op("==", attribute(Type.atom("owner_id")))]),
            ]),
            hints(["key", 0, bossId, fix]),
          ),
        "Hologram.MisuseError",
        `unknown relationship :boss in MyApp.Booking - known relationships: :assignee, :owner - ${fix}`,
      );
    });

    it("names the fix a hint gives on the left side inside a quantifier", () => {
      const outerSearch = outer(1, "search");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            Type.list([
              Type.tuple([
                Type.atom("any"),
                Type.tuple([
                  path("messages"),
                  Type.list([
                    Type.tuple([
                      outerSearch,
                      op("==", attribute(Type.atom("body"))),
                    ]),
                  ]),
                ]),
              ]),
            ]),
            hints(["key", 1, outerSearch, fix]),
          ),
        "Hologram.MisuseError",
        `unknown attribute :search in MyApp.Channel - known attributes: :id, :name, :owner_id - ${fix}`,
      );
    });

    it("skips an entry that is no hint", () => {
      const filterHints = Type.list([
        Type.atom("operand"),
        Type.tuple([
          Type.atom("operand"),
          Type.integer(0),
          search,
          Type.bitstring(fix),
        ]),
        ...Type.listToArray(hints(["operand", 0, search, fix])),
      ]);

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["guests", op("==", attribute(search))]]),
            filterHints,
          ),
        "Hologram.MisuseError",
        `unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at - ${fix}`,
      );
    });

    // An unknown right side reading a variable stays unknown whichever way the two are swapped, so
    // its fix comes ahead of the left side's.
    it("names the fix a right side's hint gives ahead of refusing the left side", () => {
      const term = Type.atom("term");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["search", op("==", attribute(term))]]),
            hints(
              [
                "operand",
                0,
                term,
                "a value from the surrounding code is pinned: ^term",
              ],
              [
                "key",
                0,
                search,
                "a value from the surrounding code is pinned, on the right side: term == ^search",
              ],
            ),
          ),
        "Hologram.MisuseError",
        "unknown attribute :term in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at - a value from the surrounding code is pinned: ^term",
      );
    });

    // The fix is about the name the right side starts at, which a relationship of the row can be too.
    it("refuses the left side ahead of a right side's later hop", () => {
      const fix =
        "a value from the surrounding code is pinned: ^owner.missing.id";
      const operand = path("owner", "missing", "id");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["search", op("==", attribute(operand))]]),
            hints(["operand", 0, operand, fix]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at",
      );
    });

    it("names the fix a right side's hint gives where its first hop is an attribute", () => {
      const fix = "a value from the surrounding code is pinned: ^name.length";
      const operand = path("name", "length");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["note", op("==", attribute(operand))]]),
            hints(["operand", 0, operand, fix]),
          ),
        "Hologram.MisuseError",
        `:name is an attribute in MyApp.Booking - a path goes through relationships, and only its last name is an attribute - ${fix}`,
      );
    });

    it("names the fix a right side's hint gives where its first hop is a to-many relationship", () => {
      const fix =
        "a value from the surrounding code is pinned: ^projects.count";
      const operand = path("projects", "count");

      assertBoxedError(
        () =>
          filterHinted(
            user,
            predicates([["email", op("==", attribute(operand))]]),
            hints(["operand", 0, operand, fix]),
          ),
        "Hologram.MisuseError",
        `:projects is a to-many relationship in MyApp.User - a path in a condition goes through to-one relationships only - ${fix}`,
      );
    });

    it("names the fix a right side's hint gives where its first hop is an inverse relationship", () => {
      const fix =
        "a value from the surrounding code is pinned: ^messages.count";
      const operand = path("messages", "count");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            predicates([["name", op("==", attribute(operand))]]),
            hints(["operand", 0, operand, fix]),
          ),
        "Hologram.MisuseError",
        `:messages is an inverse relationship in MyApp.Channel - a path in a condition goes through to-one relationships that hold their reference - ${fix}`,
      );
    });

    it("names the fix a right side's hint gives where its first hop is a derived field", () => {
      const fix =
        "a value from the surrounding code is pinned: ^first_message.body";
      const operand = path("first_message", "body");

      assertBoxedError(
        () =>
          filterHinted(
            room,
            predicates([["name", op("==", attribute(operand))]]),
            hints(["operand", 0, operand, fix]),
          ),
        "Hologram.MisuseError",
        `:first_message is a derived field in MyApp.Room - a path in a condition goes through to-one relationships that hold their reference - ${fix}`,
      );
    });

    it("names the fix a left side's hint gives where its first hop is an attribute", () => {
      const fix =
        "a value from the surrounding code is pinned, on the right side: note == ^name.length";
      const key = path("name", "length");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            Type.list([
              Type.tuple([key, op("==", attribute(Type.atom("note")))]),
            ]),
            hints(["key", 0, key, fix]),
          ),
        "Hologram.MisuseError",
        `:name is an attribute in MyApp.Booking - a path goes through relationships, and only its last name is an attribute - ${fix}`,
      );
    });

    it("refuses a right side's later hop where the triple checks it", () => {
      const fix =
        "a value from the surrounding code is pinned: ^owner.missing.id";
      const operand = path("owner", "missing", "id");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["note", op("==", attribute(operand))]]),
            hints(["operand", 0, operand, fix]),
          ),
        "Hologram.MisuseError",
        "unknown relationship :missing in MyApp.User - known relationships: :manager, :projects",
      );
    });

    it("names the fix a left side's hint gives beside a right side that is an attribute", () => {
      const guests = Type.atom("guests");
      const limit = Type.atom("limit");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["limit", op("<", attribute(guests))]]),
            hints(
              [
                "operand",
                0,
                guests,
                "a value from the surrounding code is pinned: ^guests",
              ],
              [
                "key",
                0,
                limit,
                "a value from the surrounding code is pinned, on the right side: guests > ^limit",
              ],
            ),
          ),
        "Hologram.MisuseError",
        "unknown attribute :limit in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at - a value from the surrounding code is pinned, on the right side: guests > ^limit",
      );
    });

    // A hint as the query macros leave one inside a quantifier: no fix, and the spelling that reads
    // the name on each row in scope, nearest first.
    const spelled = (position, depth, name, spellings) =>
      Type.list([
        Type.tuple([
          Type.atom(position),
          Type.integer(depth),
          name,
          Type.nil(),
          Type.list(spellings.map(Type.bitstring)),
        ]),
      ]);

    it("names the spelling that reads a field only the bound row declares", () => {
      const outerPosition = outer(1, "position");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            Type.list([
              Type.tuple([
                Type.atom("any"),
                Type.tuple([
                  path("messages"),
                  Type.list([
                    Type.tuple([outerPosition, op(">", Type.integer(1))]),
                  ]),
                ]),
              ]),
            ]),
            spelled("key", 1, outerPosition, ["message.position", "position"]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :position in MyApp.Channel - known attributes: :id, :name, :owner_id - MyApp.Message declares position, read as message.position",
      );
    });

    it("names the spelling that reads a field only the queried row declares", () => {
      const name = Type.atom("name");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified("messages", "name", Type.bitstring("x")),
            spelled("key", 1, name, ["message.name", "name"]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :name in MyApp.Message - known attributes: :body, :channel_id, :id, :position - MyApp.Channel declares name, read as name",
      );
    });

    // Where a quantifier binds the name itself, the macros leave no spelling for the queried row.
    it("names no spelling for a row the macros left none for", () => {
      const name = Type.atom("name");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified("messages", "name", Type.bitstring("x")),
            spelled("key", 1, name, ["name.name"]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :name in MyApp.Message - known attributes: :body, :channel_id, :id, :position",
      );
    });

    // The name is refused ahead of the options, which a search doesn't take here.
    it("names the spelling that reads a search's operand only the bound row declares", () => {
      const outerBody = outer(1, "body");
      const exact = [[Type.atom("mode"), Type.atom("exact")]];

      for (const opts of [Type.keywordList(exact), Type.list()]) {
        const value = Type.tuple([
          Type.atom("contains"),
          attribute(outerBody),
          opts,
        ]);

        assertBoxedError(
          () =>
            filterHinted(
              Type.alias(CHANNEL),
              quantified("messages", "body", value),
              spelled("operand", 1, outerBody, ["message.body", "body"]),
            ),
          "Hologram.MisuseError",
          "unknown attribute :body in MyApp.Channel - known attributes: :id, :name, :owner_id - MyApp.Message declares body, read as message.body",
        );
      }
    });

    it("names the spelling that reads an operand only the bound row declares", () => {
      const outerPosition = outer(1, "position");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified(
              "messages",
              "position",
              op(">", attribute(outerPosition)),
            ),
            spelled("operand", 1, outerPosition, [
              "message.position",
              "position",
            ]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :position in MyApp.Channel - known attributes: :id, :name, :owner_id - MyApp.Message declares position, read as message.position",
      );
    });

    it("names the nearest row declaring a field inside nested quantifiers", () => {
      const outerName = outer(2, "name");

      assertBoxedError(
        () =>
          filterHinted(
            user,
            Type.list([
              Type.tuple([
                Type.atom("any"),
                Type.tuple([
                  path("projects"),
                  Type.list([
                    Type.tuple([
                      Type.atom("any"),
                      Type.tuple([
                        path("tasks"),
                        Type.list([
                          Type.tuple([outerName, Type.bitstring("x")]),
                        ]),
                      ]),
                    ]),
                  ]),
                ]),
              ]),
            ]),
            spelled("key", 2, outerName, ["task.name", "project.name", "name"]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :name in MyApp.User - known attributes: :active, :email, :ends_on, :id, :level, :logins, :manager_id, :starts_on - MyApp.Project declares name, read as project.name",
      );
    });

    describe("sibling quantifiers' hints under one place, depth and name", () => {
      const outerName = outer(2, "name");

      const filters = Type.list([
        Type.tuple([
          Type.atom("any"),
          Type.tuple([
            path("projects"),
            Type.list([
              Type.tuple([
                Type.atom("any"),
                Type.tuple([
                  path("tasks"),
                  Type.list([Type.tuple([outerName, Type.bitstring("x")])]),
                ]),
              ]),
            ]),
          ]),
        ]),
      ]);

      const hinted = (...spellingLists) =>
        filterHinted(
          user,
          filters,
          Type.list(
            spellingLists.flatMap((spellings) =>
              Type.listToArray(spelled("key", 2, outerName, spellings)),
            ),
          ),
        );

      it("names the spelling they agree on", () => {
        assertBoxedError(
          () =>
            hinted(
              ["tag.name", "project.name", "name"],
              ["task.name", "project.name", "name"],
            ),
          "Hologram.MisuseError",
          "unknown attribute :name in MyApp.User - known attributes: :active, :email, :ends_on, :id, :level, :logins, :manager_id, :starts_on - MyApp.Project declares name, read as project.name",
        );
      });

      it("names no spelling for a row they spell differently", () => {
        assertBoxedError(
          () =>
            hinted(
              ["tag.name", "board.name", "name"],
              ["task.name", "project.name", "name"],
            ),
          "Hologram.MisuseError",
          "unknown attribute :name in MyApp.User - known attributes: :active, :email, :ends_on, :id, :level, :logins, :manager_id, :starts_on",
        );
      });

      // A quantifier binding the name itself leaves the queried row unspelled.
      it("names no spelling for a row one of them leaves unspelled", () => {
        const name = Type.atom("name");

        assertBoxedError(
          () =>
            filterHinted(
              Type.alias(CHANNEL),
              quantified("messages", "name", Type.bitstring("x")),
              Type.list([
                ...Type.listToArray(
                  spelled("key", 1, name, ["message.name", "name"]),
                ),
                ...Type.listToArray(spelled("key", 1, name, ["name.name"])),
              ]),
            ),
          "Hologram.MisuseError",
          "unknown attribute :name in MyApp.Message - known attributes: :body, :channel_id, :id, :position",
        );
      });
    });

    it("names the fix ahead of the spelling a row gives", () => {
      const outerPosition = outer(1, "position");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified("messages", "body", op("==", attribute(outerPosition))),
            Type.list([
              Type.tuple([
                Type.atom("operand"),
                Type.integer(1),
                outerPosition,
                Type.bitstring(fix),
                Type.list([
                  Type.bitstring("message.position"),
                  Type.bitstring("position"),
                ]),
              ]),
            ]),
          ),
        "Hologram.MisuseError",
        `unknown attribute :position in MyApp.Channel - known attributes: :id, :name, :owner_id - ${fix}`,
      );
    });

    it("leaves out a spelling when no row in scope declares the field", () => {
      const outerNope = outer(1, "nope");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            Type.list([
              Type.tuple([
                Type.atom("any"),
                Type.tuple([
                  path("messages"),
                  Type.list([
                    Type.tuple([outerNope, op(">", Type.integer(1))]),
                  ]),
                ]),
              ]),
            ]),
            spelled("key", 1, outerNope, ["message.nope", "nope"]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Channel - known attributes: :id, :name, :owner_id",
      );
    });

    it("refuses an unknown left side ahead of an operand another row declares", () => {
      const outerPosition = outer(1, "position");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified("messages", "nope", op("==", attribute(outerPosition))),
            spelled("operand", 1, outerPosition, [
              "message.position",
              "position",
            ]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Message - known attributes: :body, :channel_id, :id, :position",
      );
    });

    it("refuses a left side that can't be ordered ahead of an operand another row declares", () => {
      const outerPosition = outer(1, "position");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified(
              "messages",
              "channel_id",
              op(">", attribute(outerPosition)),
            ),
            spelled("operand", 1, outerPosition, [
              "message.position",
              "position",
            ]),
          ),
        "Hologram.MisuseError",
        "operator :> requires an orderable attribute - attribute :channel_id in MyApp.Message has type :id, and boolean, id and uuid attributes have no order to compare by",
      );
    });

    // An operand read on a row out of the scope's reach is refused where the triple is built, after
    // the predicate's own name.
    it("refuses an unknown left side ahead of an operand on a row out of reach", () => {
      assertBoxedError(
        () =>
          filter(
            Type.alias(CHANNEL),
            predicates([["nope", op("==", attribute(outer(1, "name")))]]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Channel - known attributes: :id, :name, :owner_id",
      );
    });

    it("leaves out a hint of another depth", () => {
      const outerSearch = outer(1, "search");

      assertBoxedError(
        () =>
          filterHinted(
            Type.alias(CHANNEL),
            quantified("messages", "body", op("==", attribute(outerSearch))),
            hints(["operand", 0, outerSearch, fix]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :search in MyApp.Channel - known attributes: :id, :name, :owner_id",
      );
    });

    it("leaves out a hint of another position", () => {
      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["guests", op("==", attribute(search))]]),
            hints(["key", 0, search, fix]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at",
      );
    });

    it("leaves out a hint with no fix", () => {
      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["guests", op("==", attribute(search))]]),
            hints(["operand", 0, search, null]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at",
      );
    });

    it("leaves out a hint about a path's first relationship when it refuses a later one", () => {
      const ownerBossId = path("owner", "boss", "id");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["assignee_id", op("==", attribute(ownerBossId))]]),
            hints(["operand", 0, ownerBossId, fix]),
          ),
        "Hologram.MisuseError",
        "unknown relationship :boss in MyApp.User - known relationships: :manager, :projects",
      );
    });

    it("leaves a left side's hint out of a membership of the same name", () => {
      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["search", op("in", Type.list([Type.integer(1)]))]]),
            hints(["key", 0, search, fix]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :search in MyApp.Booking - known attributes: :assignee_id, :capacity, :check_in, :check_out, :created_at, :external_ref, :guests, :held_at, :id, :level, :name, :note, :owner_id, :priority, :rating, :tier, :updated_at",
      );
    });

    it("leaves out a hint when it refuses an attribute for another reason", () => {
      const name = Type.atom("name");

      assertBoxedError(
        () =>
          filterHinted(
            booking,
            predicates([["guests", op("==", attribute(name))]]),
            hints(["operand", 0, name, fix]),
          ),
        "Hologram.MisuseError",
        "operator :== compares attribute :guests with attribute :name in MyApp.Booking, which have different types (:integer and :string) - two attributes compare when they have the same type, or when one widens to the other (:integer to :float)",
      );
    });
  });

  describe("include/2", () => {
    it("includes an inverse set", () => {
      const query = include(Type.alias(CHANNEL), Type.atom("messages"));

      assert.deepStrictEqual(query.include, {messages: baseTerm(MESSAGE)});
    });

    it("includes a single inverse", () => {
      const query = include(Type.alias(CHANNEL), Type.atom("topic"));

      assert.deepStrictEqual(query.include, {topic: baseTerm(TOPIC)});
    });

    it("includes an inverse of a to-many", () => {
      const query = include(Type.alias(LABEL), Type.atom("messages"));

      assert.deepStrictEqual(query.include, {messages: baseTerm(MESSAGE)});
    });

    it("merges two includes of one inverse", () => {
      const query = include(
        include(Type.alias(CHANNEL), Type.atom("messages")),
        Type.atom("messages"),
      );

      assert.deepStrictEqual(query.include, {messages: baseTerm(MESSAGE)});
    });

    it("raises on a function as a spec value", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("tasks"), boxedFunction((related) => related)]),
      ]);

      // A function's inspect carries a counter that depends on the functions built before it, so
      // the entry is matched up to it.
      assertBoxedError(
        () => include(project, spec),
        "Hologram.MisuseError",
        /invalid include spec entry \{:tasks, #Function<\d+\.\d+\/1 in MyModule>\} - include takes names and paths - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, \[Task\], fn tasks -> filter\(tasks, \.\.\.\) end/,
      );
    });

    it("accumulates multiple includes", () => {
      const query = include(
        include(project, Type.atom("owner")),
        Type.atom("tasks"),
      );

      assert.deepStrictEqual(query.include, {
        owner: baseTerm(USER),
        tasks: freshTerm,
      });
    });

    it("embeds a to-many relationship", () => {
      assert.deepStrictEqual(include(project, Type.atom("tasks")), {
        ...baseTerm(PROJECT),
        include: {tasks: freshTerm},
      });
    });

    it("embeds a to-one relationship", () => {
      const query = include(project, Type.atom("owner"));

      assert.deepStrictEqual(query.include, {owner: baseTerm(USER)});
    });

    it("includes several relationships from a list spec", () => {
      const spec = Type.list([Type.atom("owner"), Type.atom("tasks")]);

      const query = include(project, spec);

      assert.deepStrictEqual(query.include, {
        owner: baseTerm(USER),
        tasks: freshTerm,
      });
    });

    it("includes three levels deep", () => {
      const spec = Type.list([
        Type.tuple([
          Type.atom("manager"),
          Type.list([Type.tuple([Type.atom("manager"), Type.atom("manager")])]),
        ]),
      ]);

      const query = include(user, spec);

      assert.deepStrictEqual(query.include, {
        manager: {
          ...baseTerm(USER),
          include: {
            manager: {
              ...baseTerm(USER),
              include: {manager: baseTerm(USER)},
            },
          },
        },
      });
    });

    it("merges a repeated include at the second level", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("projects"), Type.atom("tasks")]),
      ]);

      const query = include(include(user, spec), spec);

      assert.deepStrictEqual(query.include, {
        projects: {...baseTerm(PROJECT), include: {tasks: freshTerm}},
      });
    });

    it("merges a repeated include of a relationship", () => {
      const query = include(
        include(project, Type.atom("tasks")),
        Type.atom("tasks"),
      );

      assert.deepStrictEqual(query, {
        ...baseTerm(PROJECT),
        include: {tasks: freshTerm},
      });
    });

    it("merges includes repeated in one list spec", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("projects"), Type.atom("owner")]),
        Type.tuple([Type.atom("projects"), Type.atom("tasks")]),
      ]);

      const query = include(user, spec);

      assert.deepStrictEqual(query.include, {
        projects: {
          ...baseTerm(PROJECT),
          include: {owner: baseTerm(USER), tasks: freshTerm},
        },
      });
    });

    it("merges what two includes of a relationship include", () => {
      const ownerSpec = Type.list([
        Type.tuple([Type.atom("projects"), Type.atom("owner")]),
      ]);

      const tasksSpec = Type.list([
        Type.tuple([Type.atom("projects"), Type.atom("tasks")]),
      ]);

      const query = include(include(user, ownerSpec), tasksSpec);

      assert.deepStrictEqual(query.include, {
        projects: {
          ...baseTerm(PROJECT),
          include: {owner: baseTerm(USER), tasks: freshTerm},
        },
      });
    });

    it("mixes flat and nested entries", () => {
      const spec = Type.list([
        Type.atom("manager"),
        Type.tuple([Type.atom("projects"), Type.atom("owner")]),
      ]);

      const query = include(user, spec);

      assert.deepStrictEqual(query.include, {
        manager: baseTerm(USER),
        projects: {...baseTerm(PROJECT), include: {owner: baseTerm(USER)}},
      });
    });

    it("nests a list spec", () => {
      const spec = Type.list([
        Type.tuple([
          Type.atom("projects"),
          Type.list([Type.atom("owner"), Type.atom("tasks")]),
        ]),
      ]);

      const query = include(user, spec);

      assert.deepStrictEqual(query.include, {
        projects: {
          ...baseTerm(PROJECT),
          include: {owner: baseTerm(USER), tasks: freshTerm},
        },
      });
    });

    it("nests traversal from a keyword spec", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("projects"), Type.atom("owner")]),
      ]);

      const query = include(user, spec);

      assert.deepStrictEqual(query.include, {
        projects: {...baseTerm(PROJECT), include: {owner: baseTerm(USER)}},
      });
    });

    // The relationship declaration already says how many entities are embedded, so a sub-term
    // marking a cardinality of its own would be saying something the shape cannot honour.
    it("raises on an attribute name", () => {
      assertBoxedError(
        () => include(project, Type.atom("name")),
        "Hologram.MisuseError",
        ":name is an attribute in MyApp.Project - only relationships and derived fields can be included",
      );
    });

    it("raises on an empty include spec", () => {
      assertBoxedError(
        () => include(project, Type.list([])),
        "Hologram.MisuseError",
        "include spec must not be empty",
      );
    });

    it("raises on an invalid include spec", () => {
      assertBoxedError(
        () => include(project, Type.integer(123)),
        "Hologram.MisuseError",
        "include spec must be a relationship name or a shape list, got: 123",
      );
    });

    it("raises on an invalid include spec entry", () => {
      assertBoxedError(
        () => include(project, Type.list([Type.integer(123)])),
        "Hologram.MisuseError",
        "invalid include spec entry 123 - use a relationship name or a {name, spec} pair",
      );
    });

    it("raises on a nil nested spec", () => {
      const spec = Type.list([Type.tuple([Type.atom("channel"), Type.nil()])]);

      assertBoxedError(
        () => include(Type.alias(MESSAGE), spec),
        "Hologram.MisuseError",
        "unknown relationship nil in MyApp.Channel - known relationships and derived fields: :messages, :owner, :topic",
      );
    });

    it("raises on an unknown relationship, naming the inverses among the known ones", () => {
      assertBoxedError(
        () => include(Type.alias(CHANNEL), Type.atom("x")),
        "Hologram.MisuseError",
        "unknown relationship :x in MyApp.Channel - known relationships and derived fields: :messages, :owner, :topic",
      );
    });

    it("raises on an unknown relationship", () => {
      assertBoxedError(
        () => include(project, Type.atom("x")),
        "Hologram.MisuseError",
        "unknown relationship :x in MyApp.Project - known relationships and derived fields: :owner, :tasks",
      );
    });
  });

  describe("include/2 - derived fields", () => {
    const nested = (name, nestedName) =>
      Type.list([Type.tuple([Type.atom(name), Type.atom(nestedName)])]);

    it("includes a derived value", () => {
      const query = include(room, Type.atom("message_count"));

      assert.deepStrictEqual(query.include, {message_count: null});
    });

    it("merges two includes of one derived value", () => {
      const query = include(
        include(room, Type.atom("message_count")),
        Type.atom("message_count"),
      );

      assert.deepStrictEqual(query.include, {message_count: null});
    });

    it("merges two includes of one derived set", () => {
      const query = include(
        include(room, nested("recent_messages", "channel")),
        Type.atom("recent_messages"),
      );

      assert.deepStrictEqual(query.include, {
        recent_messages: {
          ...baseTerm(POST),
          include: {channel: baseTerm(ROOM)},
        },
      });
    });

    it("includes a derived set", () => {
      const query = include(room, Type.atom("recent_messages"));

      assert.deepStrictEqual(query.include, {
        recent_messages: baseTerm(POST),
      });
    });

    it("includes a derived field holding one row", () => {
      const query = include(room, Type.atom("first_message"));

      assert.deepStrictEqual(query.include, {first_message: baseTerm(POST)});
    });

    it("nests an include under a derived set", () => {
      const query = include(room, nested("recent_messages", "channel"));

      assert.deepStrictEqual(query.include, {
        recent_messages: {
          ...baseTerm(POST),
          include: {channel: baseTerm(ROOM)},
        },
      });
    });

    it("raises on an include under a derived value", () => {
      assertBoxedError(
        () => include(room, nested("message_count", "name")),
        "Hologram.MisuseError",
        ":message_count is a :integer derived field in MyApp.Room - nothing is included under it",
      );
    });

    it("raises on a nil nested spec under a derived value", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("message_count"), Type.nil()]),
      ]);

      assertBoxedError(
        () => include(room, spec),
        "Hologram.MisuseError",
        ":message_count is a :integer derived field in MyApp.Room - nothing is included under it",
      );
    });

    it("normalizes what a derived set includes without ordering its rows", () => {
      const spec = Type.list([
        Type.atom("message_count"),
        Type.tuple([Type.atom("recent_messages"), Type.atom("channel")]),
      ]);

      const query = normalize(include(room, spec));

      assert.deepStrictEqual(query, {
        ...baseTerm(ROOM),
        include: {
          message_count: null,
          recent_messages: {
            ...baseTerm(POST),
            include: {channel: baseTerm(ROOM)},
          },
        },
        sort: [["id", "asc"]],
      });
    });
  });

  describe("include/3", () => {
    const fix = "a value from the surrounding code is pinned: ^rel";

    const rel = Type.atom("rel");

    it("builds the term include/2 builds", () => {
      const spec = Type.list([Type.atom("owner")]);

      assert.deepStrictEqual(
        includeHinted(
          project,
          spec,
          hints(["include", 0, Type.atom("owner"), fix]),
        ),
        include(project, spec),
      );
    });

    it("names the fix a hint gives when it refuses an unknown relationship", () => {
      assertBoxedError(
        () => includeHinted(project, rel, hints(["include", 0, rel, fix])),
        "Hologram.MisuseError",
        `unknown relationship :rel in MyApp.Project - known relationships and derived fields: :owner, :tasks - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses an unknown relationship in a list", () => {
      assertBoxedError(
        () =>
          includeHinted(
            project,
            Type.list([Type.atom("owner"), rel]),
            hints(["include", 0, rel, fix]),
          ),
        "Hologram.MisuseError",
        `unknown relationship :rel in MyApp.Project - known relationships and derived fields: :owner, :tasks - ${fix}`,
      );
    });

    it("leaves out a hint for a name paired with a nested spec", () => {
      assertBoxedError(
        () =>
          includeHinted(
            project,
            Type.list([Type.tuple([rel, Type.list([Type.atom("x")])])]),
            hints(["include", 0, rel, fix]),
          ),
        "Hologram.MisuseError",
        "unknown relationship :rel in MyApp.Project - known relationships and derived fields: :owner, :tasks",
      );
    });

    it("names the fix a hint gives when it refuses an attribute", () => {
      const name = Type.atom("name");

      assertBoxedError(
        () => includeHinted(project, name, hints(["include", 0, name, fix])),
        "Hologram.MisuseError",
        `:name is an attribute in MyApp.Project - only relationships and derived fields can be included - ${fix}`,
      );
    });

    // A nested spec is pinned whole or built from paths, neither of which the macros leave hints for.
    it("leaves out a hint for a name inside a nested spec", () => {
      assertBoxedError(
        () =>
          includeHinted(
            project,
            Type.list([Type.tuple([Type.atom("tasks"), Type.list([rel])])]),
            hints(["include", 0, rel, fix]),
          ),
        "Hologram.MisuseError",
        "unknown relationship :rel in MyApp.Task - known relationships and derived fields: ",
      );
    });

    it("leaves out a hint for another name", () => {
      assertBoxedError(
        () =>
          includeHinted(
            project,
            rel,
            hints(["include", 0, Type.atom("other"), fix]),
          ),
        "Hologram.MisuseError",
        "unknown relationship :rel in MyApp.Project - known relationships and derived fields: :owner, :tasks",
      );
    });
  });

  describe("normalize/1", () => {
    // A query the server built, as it reaches the browser in state or context: the struct, boxed,
    // as the stages left it - unordered by anything it wasn't sorted by, its clauses in the order
    // they were written.
    const serverQuery = (entityType, fields = {}) =>
      Type.map([
        [Type.atom("__struct__"), Type.alias("Hologram.Query")],
        [Type.atom("cardinality"), Type.atom(fields.cardinality ?? "set")],
        [Type.atom("entity"), Type.alias(entityType)],
        [Type.atom("filter"), Type.list(fields.filter ?? [])],
        [Type.atom("include"), Type.map(fields.include ?? [])],
        [Type.atom("skip"), fields.skip ?? Type.nil()],
        [
          Type.atom("sort"),
          Type.list(
            (fields.sort ?? []).map(([name, direction]) =>
              Type.tuple([Type.atom(name), Type.atom(direction)]),
            ),
          ),
        ],
        [Type.atom("source"), fields.source ?? Type.nil()],
        [Type.atom("take"), fields.take ?? Type.nil()],
        [Type.atom("trust"), Type.boolean(fields.trust ?? false)],
      ]);

    const triple = (name, operator, value) =>
      Type.tuple([
        typeof name === "string" ? Type.atom(name) : name,
        Type.atom(operator),
        value,
      ]);

    it("builds a query the server built again, as the stages here build it", () => {
      const date = Type.map([
        [Type.atom("__struct__"), Type.alias("Date")],
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(16)],
        [Type.atom("month"), Type.integer(8)],
        [Type.atom("year"), Type.integer(2026)],
      ]);

      const struct = serverQuery(TASK, {
        filter: [
          Type.tuple([
            Type.atom("or"),
            Type.list([
              Type.list([
                triple("done", "==", Type.boolean(true)),
                triple("position", ">", Type.integer(3)),
              ]),
              Type.list([
                triple(
                  "status",
                  "in",
                  Type.list([Type.atom("open"), Type.atom("blocked")]),
                ),
              ]),
            ]),
          ]),
          triple("due_on", ">=", date),
        ],
        skip: Type.integer(2),
        sort: [
          ["title", "desc"],
          ["id", "asc"],
        ],
        take: Type.integer(5),
      });

      const built = take(
        skip(
          sort(
            filter(
              task,
              Type.list([
                Type.tuple([
                  Type.atom("or"),
                  Type.list([
                    predicates([
                      ["done", Type.boolean(true)],
                      [
                        "position",
                        Type.tuple([Type.atom(">"), Type.integer(3)]),
                      ],
                    ]),
                    predicates([
                      [
                        "status",
                        Type.tuple([
                          Type.atom("in"),
                          Type.list([Type.atom("open"), Type.atom("blocked")]),
                        ]),
                      ],
                    ]),
                  ]),
                ]),
                Type.tuple([
                  Type.atom("due_on"),
                  Type.tuple([Type.atom(">="), date]),
                ]),
              ]),
            ),
            Type.list([Type.tuple([Type.atom("title"), Type.atom("desc")])]),
          ),
          Type.integer(2),
        ),
        Type.integer(5),
      );

      assert.deepStrictEqual(normalize(struct), normalize(built));
    });

    it("builds again a quantifier reading the row above and a path", () => {
      const outerName = Type.tuple([
        Type.atom("outer"),
        Type.integer(1),
        Type.atom("name"),
      ]);

      const struct = serverQuery(CHANNEL, {
        filter: [
          Type.tuple([
            Type.atom("any"),
            Type.tuple([
              Type.list([Type.atom("messages")]),
              Type.list([
                triple(
                  "body",
                  "==",
                  Type.tuple([Type.atom("attribute"), outerName]),
                ),
              ]),
            ]),
          ]),
          triple(
            Type.list([Type.atom("owner"), Type.atom("email")]),
            "==",
            Type.bitstring("a@b.c"),
          ),
        ],
      });

      const built = filter(
        Type.alias(CHANNEL),
        Type.list([
          Type.tuple([
            Type.atom("any"),
            Type.tuple([
              Type.list([Type.atom("messages")]),
              predicates([
                [
                  "body",
                  Type.tuple([
                    Type.atom("=="),
                    Type.tuple([Type.atom("attribute"), outerName]),
                  ]),
                ],
              ]),
            ]),
          ]),
          Type.tuple([
            Type.list([Type.atom("owner"), Type.atom("email")]),
            Type.bitstring("a@b.c"),
          ]),
        ]),
      );

      assert.deepStrictEqual(normalize(struct), normalize(built));
    });

    it("builds again the exact searches of a query the server built", () => {
      const struct = serverQuery(CHANNEL, {
        filter: [
          triple("name", "starts_with_exact", Type.bitstring("Ge")),
          Type.tuple([
            Type.atom("or"),
            Type.list([
              Type.list([
                triple("name", "contains_exact", Type.bitstring("a")),
              ]),
              Type.list([triple("name", "contains", Type.bitstring("b"))]),
            ]),
          ]),
          Type.tuple([
            Type.atom("any"),
            Type.tuple([
              Type.list([Type.atom("messages")]),
              Type.list([
                triple("body", "contains_exact", Type.bitstring("Hi")),
              ]),
            ]),
          ]),
        ],
      });

      // Any stage reads the struct's clauses in the order they were written.
      assert.deepStrictEqual(take(struct, Type.integer(5)).filter, [
        ["name", "starts_with_exact", "Ge"],
        {
          or: [[["name", "contains_exact", "a"]], [["name", "contains", "b"]]],
        },
        {
          filter: [["body", "contains_exact", "Hi"]],
          quantifier: "any",
          source: ["messages"],
        },
      ]);
    });

    it("builds again what a query the server built includes, nested", () => {
      const struct = serverQuery(PROJECT, {
        include: [
          [
            Type.atom("owner"),
            serverQuery(USER, {
              include: [[Type.atom("manager"), serverQuery(USER, {sort: []})]],
              sort: [],
            }),
          ],
          [Type.atom("tasks"), serverQuery(TASK)],
        ],
      });

      const built = include(
        project,
        Type.list([
          Type.tuple([Type.atom("owner"), Type.list([Type.atom("manager")])]),
          Type.atom("tasks"),
        ]),
      );

      assert.deepStrictEqual(normalize(struct), normalize(built));
    });

    it("builds again a count and a query of one row the server built", () => {
      assert.deepStrictEqual(
        normalize(serverQuery(TASK, {cardinality: "count", sort: []})),
        normalize(count(task)),
      );

      assert.deepStrictEqual(
        normalize(serverQuery(TASK, {cardinality: "one"})),
        normalize(one(task)),
      );
    });

    it("refuses a query the server built claiming trust, as trust/1 here does", () => {
      assertBoxedError(
        () => normalize(serverQuery(TASK, {trust: true})),
        "Hologram.MisuseError",
        "trust is the server's authority - a client cannot claim it",
      );
    });

    it("checks a query the server built as the stages check any", () => {
      const struct = serverQuery(TASK, {
        filter: [triple("done", "==", Type.bitstring("yes"))],
      });

      assertBoxedError(
        () => normalize(struct),
        "Hologram.MisuseError",
        '"yes" is not a value of attribute :done in MyApp.Task - the attribute has type :boolean, which takes true or false',
      );
    });

    it("refuses a struct reading a derived field's source", () => {
      const struct = serverQuery(TASK, {source: Type.atom("tasks")});

      assert.throws(
        () => normalize(struct),
        /reads the rows of a derived field's source/,
      );
    });

    it("builds again a quantifier over a source on the row above, keyed by an outer name", () => {
      const outerKey = Type.tuple([
        Type.atom("outer"),
        Type.integer(1),
        Type.atom("name"),
      ]);

      const outerSource = Type.tuple([
        Type.atom("outer"),
        Type.integer(1),
        Type.list([Type.atom("messages")]),
      ]);

      const innerQuantifier = (condition) =>
        Type.tuple([
          Type.atom("none"),
          Type.tuple([outerSource, Type.list(condition)]),
        ]);

      const struct = serverQuery(CHANNEL, {
        filter: [
          Type.tuple([
            Type.atom("any"),
            Type.tuple([
              Type.list([Type.atom("messages")]),
              Type.list([
                triple(outerKey, "!=", Type.nil()),
                innerQuantifier([]),
              ]),
            ]),
          ]),
        ],
      });

      const built = filter(
        Type.alias(CHANNEL),
        Type.list([
          Type.tuple([
            Type.atom("any"),
            Type.tuple([
              Type.list([Type.atom("messages")]),
              Type.list([
                Type.tuple([
                  outerKey,
                  Type.tuple([Type.atom("!="), Type.nil()]),
                ]),
                innerQuantifier([]),
              ]),
            ]),
          ]),
        ]),
      );

      assert.deepStrictEqual(normalize(struct), normalize(built));
    });

    it("builds again a query as the stages left it, before normalizing", () => {
      const struct = serverQuery(PROJECT, {
        cardinality: "count",
        include: [[Type.atom("tasks"), serverQuery(TASK)]],
        skip: Type.integer(1),
        sort: [["name", "desc"]],
      });

      const built = count(
        skip(
          sort(
            include(project, Type.list([Type.atom("tasks")])),
            Type.list([Type.tuple([Type.atom("name"), Type.atom("desc")])]),
          ),
          Type.integer(1),
        ),
      );

      assert.deepStrictEqual(normalize(struct), normalize(built));
    });

    it("runs a stage on a query the server built", () => {
      const struct = serverQuery(TASK, {
        filter: [triple("done", "==", Type.boolean(true))],
      });

      assert.deepStrictEqual(
        normalize(sort(struct, Type.atom("title"))),
        normalize(
          sort(
            filter(task, predicates([["done", Type.boolean(true)]])),
            Type.atom("title"),
          ),
        ),
      );
    });

    it("sorts a nested quantifier's predicates and keys naming a row above", () => {
      const outerKey = (name) =>
        Type.tuple([Type.atom("outer"), Type.integer(1), Type.atom(name)]);

      const valueOf = (key) =>
        key === "owner_id" ? "02wLIRxqmq3AUo6vl2OW37" : "x";

      const nested = (keys) =>
        Type.list([
          Type.tuple([
            Type.atom("any"),
            Type.tuple([
              Type.list([Type.atom("messages")]),
              Type.list(
                keys.map((key) =>
                  Type.tuple([outerKey(key), Type.bitstring(valueOf(key))]),
                ),
              ),
            ]),
          ]),
        ]);

      const first = normalize(
        filter(Type.alias(CHANNEL), nested(["owner_id", "name"])),
      );
      const second = normalize(
        filter(Type.alias(CHANNEL), nested(["name", "owner_id"])),
      );

      assert.deepStrictEqual(first, second);

      assert.deepStrictEqual(first.filter[0].filter, [
        [{name: "name", outer: 1}, "==", "x"],
        [{name: "owner_id", outer: 1}, "==", "02wLIRxqmq3AUo6vl2OW37"],
      ]);
    });

    it("sorts a quantifier's predicates and the quantifiers among the clauses", () => {
      const quantifier = (kind, entries) =>
        Type.tuple([
          Type.atom(kind),
          Type.tuple([Type.list([Type.atom("messages")]), predicates(entries)]),
        ]);

      const query = normalize(
        filter(
          Type.alias(CHANNEL),
          Type.list([
            Type.tuple([Type.atom("name"), Type.bitstring("general")]),
            quantifier("none", [
              ["position", Type.integer(2)],
              ["body", Type.bitstring("b")],
            ]),
            quantifier("any", []),
          ]),
        ),
      );

      // This tier's order is its own: a quantifier sorts by its kind among the triples' names.
      assert.deepStrictEqual(query.filter, [
        {filter: [], quantifier: "any", source: ["messages"]},
        ["name", "==", "general"],
        {
          filter: [
            ["body", "==", "b"],
            ["position", "==", 2],
          ],
          quantifier: "none",
          source: ["messages"],
        },
      ]);
    });

    it("orders an included inverse set by its declared order, then by id", () => {
      const query = normalize(
        include(Type.alias(CHANNEL), Type.atom("messages")),
      );

      assert.deepStrictEqual(query.include.messages.sort, [
        ["position", "asc"],
        ["id", "asc"],
      ]);
    });

    it("orders an included inverse set by a declared list, directions kept, then by id", () => {
      const query = normalize(
        include(Type.alias(BOARD), Type.atom("messages")),
      );

      assert.deepStrictEqual(query.include.messages.sort, [
        ["position", "desc"],
        ["body", "asc"],
        ["id", "asc"],
      ]);
    });

    it("orders an included stored to-many by its declared order, then by id", () => {
      const query = normalize(include(Type.alias(BINDER), Type.atom("labels")));

      assert.deepStrictEqual(query.include.labels.sort, [
        ["name", "desc"],
        ["id", "asc"],
      ]);
    });

    it("normalizes a term including an inverse the same way twice", () => {
      const query = normalize(
        include(Type.alias(CHANNEL), Type.atom("messages")),
      );

      assert.deepStrictEqual(normalize(query), query);
    });

    it("orders an included inverse set declaring no order by id", () => {
      const query = normalize(
        include(Type.alias(LABEL), Type.atom("messages")),
      );

      assert.deepStrictEqual(query.include.messages.sort, [["id", "asc"]]);
    });

    it("gives an included single inverse no order", () => {
      const query = normalize(include(Type.alias(CHANNEL), Type.atom("topic")));

      assert.deepStrictEqual(query.include.topic.sort, []);
    });

    it("appends an ascending id tiebreaker to orderings", () => {
      const query = normalize(sort(task, Type.atom("position")));

      assert.deepStrictEqual(query.sort, [
        ["position", "asc"],
        ["id", "asc"],
      ]);
    });

    it("defaults an empty ordering to the id order", () => {
      assert.deepStrictEqual(normalize(task), {
        ...freshTerm,
        sort: [["id", "asc"]],
      });
    });

    it("drops the ordering from counting queries", () => {
      const query = normalize(count(sort(task, Type.atom("position"))));

      assert.deepStrictEqual(query.sort, []);
    });

    it("is idempotent", () => {
      const normalized = normalize(
        sort(
          include(
            filter(
              project,
              predicates([
                ["name", Type.bitstring("Board")],
                [
                  "or",
                  disjunction(
                    [["name", Type.bitstring("Site")]],
                    [["id", Type.bitstring("02wLIRxqmq3AUo6vl2OW37")]],
                  ),
                ],
              ]),
            ),
            Type.atom("tasks"),
          ),
          Type.atom("name"),
        ),
      );

      assert.deepStrictEqual(normalize(normalized), normalized);
    });

    it("leaves orderings already keyed by id untouched", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("id"), Type.atom("desc")]),
      ]);

      assert.deepStrictEqual(normalize(sort(task, spec)).sort, [
        ["id", "desc"],
      ]);
    });

    it("sorts the alternatives of a disjunction and the predicates inside them", () => {
      const value = disjunction(
        [["title", Type.bitstring("x")]],
        [
          ["position", Type.integer(1)],
          ["done", Type.boolean(true)],
        ],
      );

      const query = normalize(filter(task, predicates([["or", value]])));

      assert.deepStrictEqual(query.filter, [
        {
          or: [
            [
              ["done", "==", true],
              ["position", "==", 1],
            ],
            [["title", "==", "x"]],
          ],
        },
      ]);
    });

    it("sorts nested disjunctions recursively", () => {
      const inner = disjunction(
        [["status", Type.atom("open")]],
        [["status", Type.atom("done")]],
      );

      const value = disjunction(
        [
          ["position", Type.integer(1)],
          ["or", inner],
        ],
        [["done", Type.boolean(true)]],
      );

      const query = normalize(
        filter(
          task,
          predicates([
            ["title", Type.bitstring("x")],
            ["or", value],
          ]),
        ),
      );

      assert.deepStrictEqual(query.filter, [
        {
          or: [
            [["done", "==", true]],
            [
              {or: [[["status", "==", "done"]], [["status", "==", "open"]]]},
              ["position", "==", 1],
            ],
          ],
        },
        ["title", "==", "x"],
      ]);
    });

    it("normalizes includes nested under a to-one include", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("owner"), Type.atom("projects")]),
      ]);

      const query = normalize(include(project, spec));

      assert.deepStrictEqual(query.include.owner.sort, []);

      assert.deepStrictEqual(query.include.owner.include.projects.sort, [
        ["id", "asc"],
      ]);
    });

    it("normalizes to-many sub-terms", () => {
      const query = normalize(
        narrowedInclude(project, "tasks", (related) =>
          filter(
            related,
            predicates([
              ["title", Type.bitstring("x")],
              ["done", Type.boolean(true)],
            ]),
          ),
        ),
      );

      assert.deepStrictEqual(query.include.tasks.filter, [
        ["done", "==", true],
        ["title", "==", "x"],
      ]);

      assert.deepStrictEqual(query.include.tasks.sort, [["id", "asc"]]);
    });

    it("skips ordering for to-one includes", () => {
      const query = normalize(include(project, Type.atom("owner")));

      assert.deepStrictEqual(query.include.owner.sort, []);
    });

    it("sorts filter predicates canonically", () => {
      const query = normalize(
        filter(
          task,
          predicates([
            ["title", Type.bitstring("x")],
            ["done", Type.boolean(true)],
          ]),
        ),
      );

      assert.deepStrictEqual(query.filter, [
        ["done", "==", true],
        ["title", "==", "x"],
      ]);
    });
  });

  describe("one/1", () => {
    it("marks the query as single-result", () => {
      assert.deepStrictEqual(one(task), {...freshTerm, cardinality: "one"});
    });

    it("raises when cardinality is already marked", () => {
      assertBoxedError(
        () => one(count(task)),
        "Hologram.MisuseError",
        "cardinality is already set to :count",
      );
    });
  });

  describe("pinned_value/1", () => {
    const pinnedValue = Elixir_Hologram_Query_Stage["pinned_value/1"];

    it("returns a value that is no tuple", () => {
      for (const value of [
        Type.nil(),
        Type.bitstring("my_value"),
        Type.integer(7),
        Type.atom("my_value"),
        Type.list([Type.integer(1)]),
      ]) {
        assert.strictEqual(pinnedValue(value), value);
      }
    });

    it("raises on a tuple", () => {
      assertBoxedError(
        () =>
          pinnedValue(Type.tuple([Type.atom("attribute"), Type.atom("title")])),
        "Hologram.MisuseError",
        "a pinned value can't be a tuple, got: {:attribute, :title} - to compare with another attribute, write its name without the pin",
      );
    });
  });

  describe("skip/2", () => {
    it("sets how many results it skips", () => {
      assert.deepStrictEqual(skip(task, Type.integer(20)), {
        ...freshTerm,
        skip: 20,
      });
    });

    it("raises on a negative count", () => {
      assertBoxedError(
        () => skip(task, Type.integer(-5)),
        "Hologram.MisuseError",
        "skip must be a non-negative integer, got: -5",
      );
    });

    it("replaces a prior skip", () => {
      assert.equal(
        skip(skip(task, Type.integer(20)), Type.integer(40)).skip,
        40,
      );
    });
  });

  describe("sort/2", () => {
    it("defaults a bare attribute name to ascending", () => {
      assert.deepStrictEqual(sort(task, Type.atom("title")).sort, [
        ["title", "asc"],
      ]);
    });

    it("defaults list entries to ascending", () => {
      const spec = Type.list([Type.atom("title"), Type.atom("done")]);

      assert.deepStrictEqual(sort(task, spec).sort, [
        ["title", "asc"],
        ["done", "asc"],
      ]);
    });

    it("accepts a keyword spec with directions", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("title"), Type.atom("desc")]),
      ]);

      assert.deepStrictEqual(sort(task, spec).sort, [["title", "desc"]]);
    });

    it("accepts a mixed list of names and direction tuples", () => {
      const spec = Type.list([
        Type.atom("done"),
        Type.tuple([Type.atom("title"), Type.atom("desc")]),
      ]);

      assert.deepStrictEqual(sort(task, spec).sort, [
        ["done", "asc"],
        ["title", "desc"],
      ]);
    });

    it("replaces a prior sort", () => {
      const query = sort(sort(task, Type.atom("done")), Type.atom("title"));

      assert.deepStrictEqual(query.sort, [["title", "asc"]]);
    });

    it("sorts by a system attribute", () => {
      assert.deepStrictEqual(sort(task, Type.atom("created_at")).sort, [
        ["created_at", "asc"],
      ]);
    });

    // The declared `values:` list is the order, so nothing about an enum keeps it from being an
    // ordering key - both executors sort by a value's position in that list.
    it("sorts by an enum attribute", () => {
      assert.deepStrictEqual(sort(task, Type.atom("status")).sort, [
        ["status", "asc"],
      ]);
    });

    it("raises on a non-atom spec", () => {
      assertBoxedError(
        () => sort(task, Type.integer(123)),
        "Hologram.MisuseError",
        "sort spec must be an attribute name or a list, got: 123",
      );
    });

    it("raises on an invalid entry", () => {
      assertBoxedError(
        () => sort(task, Type.list([Type.integer(123)])),
        "Hologram.MisuseError",
        "invalid sort entry 123 - use an attribute name or an {attribute, :asc | :desc} tuple",
      );
    });

    it("raises on an invalid direction", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("title"), Type.atom("down")]),
      ]);

      assertBoxedError(
        () => sort(task, spec),
        "Hologram.MisuseError",
        "invalid direction :down for attribute :title - use :asc or :desc",
      );
    });

    it("raises on a relationship name", () => {
      assertBoxedError(
        () => sort(Type.alias(PROJECT), Type.atom("tasks")),
        "Hologram.MisuseError",
        ":tasks is a relationship in MyApp.Project - only attributes can be ordered",
      );
    });

    // A reference field is not among the attributes on either tier - a relationship is followed,
    // never ordered by.
    it("raises on a to-one reference field", () => {
      assertBoxedError(
        () => sort(Type.alias(PROJECT), Type.atom("owner_id")),
        "Hologram.MisuseError",
        "unknown attribute :owner_id in MyApp.Project - known attributes: :id, :name",
      );
    });

    it("raises on an unknown attribute", () => {
      assertBoxedError(
        () => sort(task, Type.atom("x")),
        "Hologram.MisuseError",
        "unknown attribute :x in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });
  });

  describe("sort/2 - derived fields", () => {
    const entry = (name, direction) =>
      Type.list([Type.tuple([Type.atom(name), Type.atom(direction)])]);

    it("sorts by a derived value", () => {
      const query = sort(room, entry("message_count", "desc"));

      assert.deepStrictEqual(query.sort, [["message_count", "desc"]]);
    });

    it("sorts by a derived enum", () => {
      const query = sort(post, Type.atom("tier"));

      assert.deepStrictEqual(query.sort, [["tier", "asc"]]);
    });

    it("raises on a derived string", () => {
      assertBoxedError(
        () => sort(post, Type.atom("channel_name")),
        "Hologram.MisuseError",
        ":channel_name is a derived string in MyApp.Post - a string is ordered by the sort key stored with it, which a computed string has none of",
      );
    });

    it("raises on a derived field holding a set", () => {
      assertBoxedError(
        () => sort(room, Type.atom("recent_messages")),
        "Hologram.MisuseError",
        ":recent_messages is a derived field holding a set of rows in MyApp.Room - only attributes can be ordered",
      );
    });

    it("raises on a derived field holding one row", () => {
      assertBoxedError(
        () => sort(room, Type.atom("first_message")),
        "Hologram.MisuseError",
        ":first_message is a derived field holding one row in MyApp.Room - only attributes can be ordered",
      );
    });

    it("raises on an unknown name, listing the derived values it can sort by", () => {
      assertBoxedError(
        () => sort(post, Type.atom("nope")),
        "Hologram.MisuseError",
        "unknown attribute :nope in MyApp.Post - known attributes: :body, :created_at, :id, :later_count, :position, :tier, :updated_at",
      );
    });
  });

  describe("sort/3", () => {
    const fix = "a value from the surrounding code is pinned: ^sort_field";

    const sortField = Type.atom("sort_field");

    it("builds the term sort/2 builds", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("title"), Type.atom("desc")]),
      ]);

      assert.deepStrictEqual(
        sortHinted(task, spec, hints(["sort", 0, Type.atom("title"), fix])),
        sort(task, spec),
      );
    });

    it("names the fix a hint gives when it refuses an unknown attribute", () => {
      assertBoxedError(
        () => sortHinted(task, sortField, hints(["sort", 0, sortField, fix])),
        "Hologram.MisuseError",
        `unknown attribute :sort_field in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses an unknown attribute paired with a direction", () => {
      const spec = Type.list([Type.tuple([sortField, Type.atom("desc")])]);

      assertBoxedError(
        () => sortHinted(task, spec, hints(["sort", 0, sortField, fix])),
        "Hologram.MisuseError",
        `unknown attribute :sort_field in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title - ${fix}`,
      );
    });

    it("names the fix a hint gives when it refuses a relationship", () => {
      const tasks = Type.atom("tasks");

      assertBoxedError(
        () =>
          sortHinted(
            Type.alias(PROJECT),
            tasks,
            hints(["sort", 0, tasks, fix]),
          ),
        "Hologram.MisuseError",
        `:tasks is a relationship in MyApp.Project - only attributes can be ordered - ${fix}`,
      );
    });

    it("leaves out a hint with no fix", () => {
      assertBoxedError(
        () => sortHinted(task, sortField, hints(["sort", 0, sortField, null])),
        "Hologram.MisuseError",
        "unknown attribute :sort_field in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });

    it("leaves out a hint for another name", () => {
      assertBoxedError(
        () =>
          sortHinted(
            task,
            sortField,
            hints(["sort", 0, Type.atom("other"), fix]),
          ),
        "Hologram.MisuseError",
        "unknown attribute :sort_field in MyApp.Task - known attributes: :created_at, :done, :due_on, :id, :position, :starts_at, :status, :title",
      );
    });
  });

  // The struct is what Interpreter.inspect prints for a query, so its text is what's compared.
  describe("structFromTerm()", () => {
    const channel = Type.alias(CHANNEL);
    const shelf = Type.alias(SHELF);

    const atoms = (...names) => Type.list(names.map(Type.atom));

    const attribute = (name) =>
      Type.tuple([Type.atom("attribute"), nameTerm(name)]);

    const nameTerm = (name) =>
      typeof name === "string" ? Type.atom(name) : name;

    const op = (operator, value) => Type.tuple([Type.atom(operator), value]);

    const outer = (levels, name) =>
      Type.tuple([Type.atom("outer"), Type.integer(levels), nameTerm(name)]);

    const pairs = (...entries) =>
      Type.list(
        entries.map(([name, value]) => Type.tuple([nameTerm(name), value])),
      );

    const quantified = (kind, source, ...entries) =>
      pairs([kind, Type.tuple([source, pairs(...entries)])]);

    // The same way back: the stages build the struct again as the term it was made from.
    const assertStruct = (term, expected) => {
      const struct = structFromTerm(term);

      assert.equal(Interpreter.inspect(struct), expected);
      assert.deepStrictEqual(normalize(struct), normalize(term));
    };

    // The test stand-in for Macro.inspect_atom/3 quotes an operator's name, which the bundle's
    // transpiled function doesn't.
    const assertFilter = (query, spec, expected) => {
      const term = filter(query, spec);

      assertStruct(
        term,
        `%Hologram.Query{entity: ${term.entity}, filter: ${expected}}`,
      );
    };

    it("holds every field of the server's struct", () => {
      const expected = Type.struct("Hologram.Query", [
        [Type.atom("cardinality"), Type.atom("set")],
        [Type.atom("entity"), task],
        [Type.atom("filter"), Type.list()],
        [Type.atom("include"), Type.map()],
        [Type.atom("skip"), Type.nil()],
        [Type.atom("sort"), Type.list()],
        [Type.atom("source"), Type.nil()],
        [Type.atom("take"), Type.nil()],
        [Type.atom("trust"), Type.boolean(false)],
      ]);

      assert.deepStrictEqual(structFromTerm(freshTerm), expected);
    });

    it("converts a query with only an entity type", () => {
      assertStruct(freshTerm, "%Hologram.Query{entity: MyApp.Task}");
    });

    it("converts the cardinality", () => {
      assertStruct(
        count(task),
        "%Hologram.Query{cardinality: :count, entity: MyApp.Task}",
      );

      assertStruct(
        one(task),
        "%Hologram.Query{cardinality: :one, entity: MyApp.Task}",
      );
    });

    it("converts an include with a nested query", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("owner"), Type.atom("manager")]),
      ]);

      assertStruct(
        include(project, spec),
        "%Hologram.Query{entity: MyApp.Project, include: %{owner: %Hologram.Query{entity: MyApp.User, include: %{manager: %Hologram.Query{entity: MyApp.User}}}}}",
      );
    });

    it("converts an include of a derived value", () => {
      assertStruct(
        include(room, Type.atom("message_count")),
        "%Hologram.Query{entity: MyApp.Room, include: %{message_count: nil}}",
      );
    });

    it("converts the sort", () => {
      const spec = Type.list([
        Type.tuple([Type.atom("title"), Type.atom("desc")]),
        Type.atom("position"),
      ]);

      assertStruct(
        sort(task, spec),
        "%Hologram.Query{entity: MyApp.Task, sort: [title: :desc, position: :asc]}",
      );
    });

    it("converts the skip and the take", () => {
      assertStruct(
        take(skip(task, Type.integer(0)), Type.integer(5)),
        "%Hologram.Query{entity: MyApp.Task, skip: 0, take: 5}",
      );
    });

    it("converts a view bound past what a Number holds", () => {
      assertStruct(
        take(task, Type.integer(9007199254740993n)),
        "%Hologram.Query{entity: MyApp.Task, take: 9007199254740993}",
      );
    });

    it("converts a disjunction", () => {
      assertFilter(
        task,
        pairs([
          "or",
          disjunction(
            [
              ["done", Type.boolean(true)],
              ["position", op(">", Type.integer(3))],
            ],
            [["title", Type.bitstring("a")]],
          ),
        ]),
        '[or: [[{:done, :"==", true}, {:position, :">", 3}], [{:title, :"==", "a"}]]]',
      );
    });

    for (const quantifier of ["all", "any", "none"]) {
      it(`converts the ${quantifier} quantifier`, () => {
        assertFilter(
          channel,
          quantified(quantifier, atoms("messages"), [
            "position",
            Type.integer(1),
          ]),
          `[${quantifier}: {[:messages], [{:position, :"==", 1}]}]`,
        );
      });
    }

    it("converts a quantifier with no condition", () => {
      assertFilter(
        channel,
        quantified("none", atoms("messages")),
        "[none: {[:messages], []}]",
      );
    });

    it("converts a disjunction inside a quantifier, a name of the row above in it", () => {
      const alternatives = Type.list([
        pairs([outer(1, "tier"), Type.atom("high")]),
        pairs(["priority", Type.atom("low")]),
      ]);

      assertFilter(
        shelf,
        quantified("any", atoms("items"), ["or", alternatives]),
        '[any: {[:items], [or: [[{{:outer, 1, :tier}, :"==", :high}], [{:priority, :"==", :low}]]]}]',
      );
    });

    it("converts a quantifier over a derived set", () => {
      assertFilter(
        room,
        quantified("any", atoms("recent_messages"), [
          "position",
          Type.integer(1),
        ]),
        '[any: {[:recent_messages], [{:position, :"==", 1}]}]',
      );
    });

    it("converts nested quantifiers, the inner one's source on a row above", () => {
      const inner = Type.tuple([
        outer(1, atoms("projects")),
        pairs(["name", Type.bitstring("a")]),
      ]);

      assertFilter(
        user,
        quantified("any", atoms("projects", "tasks"), ["none", inner]),
        '[any: {[:projects, :tasks], [none: {{:outer, 1, [:projects]}, [{:name, :"==", "a"}]}]}]',
      );
    });

    it("converts a path", () => {
      assertFilter(
        booking,
        pairs([atoms("owner", "starts_on"), Type.nil()]),
        '[{[:owner, :starts_on], :"==", nil}]',
      );

      assertFilter(
        booking,
        pairs([atoms("owner", "manager", "logins"), Type.integer(2)]),
        '[{[:owner, :manager, :logins], :"==", 2}]',
      );
    });

    // The row the clause is about has no attribute of that name, so by that row's type the value would
    // be read as an id, and print as a string.
    it("converts a name of a row above, its value read by that row's type", () => {
      assertFilter(
        shelf,
        quantified("any", atoms("items"), [
          outer(1, "tier"),
          Type.atom("high"),
        ]),
        '[any: {[:items], [{{:outer, 1, :tier}, :"==", :high}]}]',
      );

      const inner = Type.tuple([
        atoms("tasks"),
        pairs([
          outer(2, atoms("manager", "logins")),
          op("in", Type.list([Type.integer(1), Type.integer(2)])),
        ]),
      ]);

      assertFilter(
        user,
        quantified("any", atoms("projects"), ["any", inner]),
        "[any: {[:projects], [any: {[:tasks], [{{:outer, 2, [:manager, :logins]}, :in, [1, 2]}]}]}]",
      );
    });

    it("converts an attribute operand", () => {
      assertFilter(
        booking,
        pairs(["check_in", op("<", attribute("check_out"))]),
        '[{:check_in, :"<", {:attribute, :check_out}}]',
      );

      assertFilter(
        booking,
        pairs(["name", attribute(atoms("owner", "email"))]),
        '[{:name, :"==", {:attribute, [:owner, :email]}}]',
      );

      assertFilter(
        shelf,
        quantified("any", atoms("items"), [
          "priority",
          attribute(outer(1, "floor")),
        ]),
        '[any: {[:items], [{:priority, :"==", {:attribute, {:outer, 1, :floor}}}]}]',
      );
    });

    it("converts a membership list, each item by the attribute's type", () => {
      const statuses = Type.list([Type.atom("open"), Type.nil()]);

      assertFilter(
        task,
        pairs(["status", statuses]),
        "[{:status, :in, [:open, nil]}]",
      );

      assertFilter(
        task,
        pairs(["status", op("not_in", statuses)]),
        "[{:status, :not_in, [:open, nil]}]",
      );
    });

    it("converts a search, an exact one with the operator the server holds", () => {
      const exact = Type.keywordList([[Type.atom("mode"), Type.atom("exact")]]);
      const text = Type.bitstring("ab");

      for (const operator of ["contains", "starts_with"]) {
        assertFilter(
          task,
          pairs(["title", op(operator, text)]),
          `[{:title, :${operator}, "ab"}]`,
        );

        assertFilter(
          task,
          pairs(["title", Type.tuple([Type.atom(operator), text, exact])]),
          `[{:title, :${operator}_exact, "ab"}]`,
        );
      }
    });

    it("converts a value of each attribute type", () => {
      const id = "02wLIRxqmq3AUo6vl2OW37";
      const uuid = "018f0000-0000-7000-8000-000000000001";

      for (const [query, name, value, expected] of [
        [task, "done", Type.boolean(false), "false"],
        [task, "id", Type.bitstring(id), `"${id}"`],
        [task, "position", Type.integer(-3), "-3"],
        [task, "position", Type.integer(9007199254740993n), "9007199254740993"],
        [task, "status", Type.atom("blocked"), ":blocked"],
        [task, "title", Type.bitstring("ż"), '"ż"'],
        [task, "title", Type.nil(), "nil"],
        [booking, "external_ref", Type.bitstring(uuid), `"${uuid}"`],
        [booking, "owner_id", Type.bitstring(id), `"${id}"`],
        [booking, "rating", Type.float(1.5), "1.5"],
        // The term holds a float for an integer given for a float attribute.
        [booking, "rating", Type.integer(1), "1.0"],
        [Type.alias(ORDER), "state", Type.alias("Status.Done"), "Status.Done"],
        [post, "later_count", Type.integer(2), "2"],
        [post, "tier", Type.atom("low"), ":low"],
      ]) {
        assertFilter(
          query,
          pairs([name, value]),
          `[{:${name}, :"==", ${expected}}]`,
        );
      }
    });

    it("converts a date, a datetime and a time", () => {
      const calendar = [Type.atom("calendar"), Type.alias("Calendar.ISO")];

      const microsecond = [
        Type.atom("microsecond"),
        Type.tuple([Type.integer(120000), Type.integer(6)]),
      ];

      const date = [
        [Type.atom("day"), Type.integer(16)],
        [Type.atom("month"), Type.integer(8)],
        [Type.atom("year"), Type.integer(2026)],
      ];

      const time = [
        [Type.atom("hour"), Type.integer(9)],
        [Type.atom("minute"), Type.integer(30)],
        [Type.atom("second"), Type.integer(5)],
        microsecond,
      ];

      const zone = [
        [Type.atom("std_offset"), Type.integer(0)],
        [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
        [Type.atom("utc_offset"), Type.integer(0)],
        [Type.atom("zone_abbr"), Type.bitstring("UTC")],
      ];

      for (const [name, value] of [
        [
          "created_at",
          Type.struct("DateTime", [calendar, ...date, ...time, ...zone]),
        ],
        ["due_on", Type.struct("Date", [calendar, ...date])],
        ["starts_at", Type.struct("Time", [calendar, ...time])],
      ]) {
        const term = filter(task, pairs([name, value]));
        const struct = structFromTerm(term);
        const [clause] = Type.listToArray(field(struct, "filter"));

        assert.isTrue(
          Interpreter.isStrictlyEqual(Type.tupleGet(clause, 2), value),
        );

        assert.deepStrictEqual(normalize(struct), normalize(term));
      }
    });

    it("returns null for an object with other keys than a term's", () => {
      const {take: _take, ...missingKey} = freshTerm;
      const extraKey = {...freshTerm, source: null};

      for (const object of [missingKey, extraKey]) {
        assert.isNull(structFromTerm(object));

        assert.isNull(
          structFromTerm({...baseTerm(PROJECT), include: {tasks: object}}),
        );
      }
    });

    it("raises for a filter on an entity type the model doesn't hold", () => {
      const term = {
        ...baseTerm("MyApp.Unknown"),
        filter: [["title", "==", "a"]],
      };

      assert.throws(
        () => structFromTerm(term),
        "entity type MyApp.Unknown is not part of this build's data model",
      );
    });

    it("converts a query of an entity type the model doesn't hold when no value's type is read", () => {
      assert.equal(
        Interpreter.inspect(structFromTerm(baseTerm("MyApp.Unknown"))),
        "%Hologram.Query{entity: MyApp.Unknown}",
      );
    });
  });

  describe("take/2", () => {
    it("accepts zero", () => {
      assert.equal(take(task, Type.integer(0)).take, 0);
    });

    it("composes with other stages", () => {
      const query = take(skip(task, Type.integer(20)), Type.integer(50));

      assert.equal(query.skip, 20);
      assert.equal(query.take, 50);
    });

    it("sets how many results it takes", () => {
      assert.deepStrictEqual(take(task, Type.integer(50)), {
        ...freshTerm,
        take: 50,
      });
    });

    it("raises on a negative count", () => {
      assertBoxedError(
        () => take(task, Type.integer(-5)),
        "Hologram.MisuseError",
        "take must be a non-negative integer, got: -5",
      );
    });

    it("raises on a non-integer count", () => {
      assertBoxedError(
        () => take(task, Type.float(5.0)),
        "Hologram.MisuseError",
        "take must be a non-negative integer, got: 5.0",
      );
    });

    it("replaces a prior take", () => {
      assert.equal(
        take(take(task, Type.integer(50)), Type.integer(100)).take,
        100,
      );
    });
  });

  // A stage takes the module a query starts from or the term the stage before it returned, and
  // the term it hands on is what the kernel reads - so what a stage refuses is what the client
  // could not have answered anyway.
  describe("the query a stage starts from", () => {
    it("carries the stages already applied", () => {
      const query = skip(take(task, Type.integer(5)), Type.integer(10));

      assert.equal(query.take, 5);
      assert.equal(query.skip, 10);
      assert.equal(query.entity, TASK);
    });

    it("raises for a value that is neither a module nor a term", () => {
      assertBoxedError(
        () => take(Type.bitstring("MyApp.Task"), Type.integer(5)),
        "Hologram.MisuseError",
        '"MyApp.Task" is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive',
      );
    });

    // A type whose rows never reach a client is one this side cannot answer for, so it is
    // refused where the server would refuse a module that is not an entity type at all.
    it("raises for a type this build never told the client about", () => {
      assertBoxedError(
        () => take(Type.alias("MyApp.Unknown"), Type.integer(5)),
        "Hologram.MisuseError",
        'MyApp.Unknown is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive',
      );
    });
  });
});
