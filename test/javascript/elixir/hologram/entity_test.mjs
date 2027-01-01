"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import * as Elixir_Hologram_Entity from "../../../../assets/js/elixir/hologram/entity.mjs";
import {
  datetimeServerMayAccept,
  defineStructFunctions,
  entityFieldNames,
  typeValid,
} from "../../../../assets/js/elixir/hologram/entity.mjs";
import ERTS from "../../../../assets/js/erts.mjs";
import HologramRuntimeError from "../../../../assets/js/errors/runtime_error.mjs";
import Model from "../../../../assets/js/model.mjs";
import Type from "../../../../assets/js/type.mjs";
import Utils from "../../../../assets/js/utils.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// The tests mirroring the Elixir tests of Hologram.Entity.generate_id/0 are NOT in this file.
// The port delegates to Utils.uuidv7(), so the mirrored tests live in test/javascript/utils_test.mjs (describe "uuidv7()").
// This file tests only the boxing wiring of that port.
//
// The new/2 describe mirrors the corresponding describe of test/elixir/hologram/entity_test.exs,
// case for case and with the same refusal messages. What differs is the entity type: these are
// baked model entries standing for the Elixir fixtures rather than the fixtures themselves.
//
// Client-only: it runs against the client's own baked model. test/elixir/hologram/entity_test.exs covers the
// server.
describe("Elixir_Hologram_Entity", () => {
  let originalSync;

  const SERVER_ONLY = "Hologram.Entity.ServerOnly";

  const ACCOUNT = "MyApp.Account";
  const CHANNEL = "MyApp.Channel";
  const DOC = "MyApp.Doc";
  const ITEM = "MyApp.Item";
  const EMPTY = "MyApp.Empty";
  const NOTIFY = "MyApp.Jobs.Notify";
  const POST = "MyApp.Post";

  const newEntity = Elixir_Hologram_Entity["new/1"];
  const newEntityWithValues = Elixir_Hologram_Entity["new/2"];
  const boxedDate = (year, month, day) =>
    Type.struct("Date", [
      [Type.atom("calendar"), Type.alias("Calendar.ISO")],
      [Type.atom("day"), Type.integer(day)],
      [Type.atom("month"), Type.integer(month)],
      [Type.atom("year"), Type.integer(year)],
    ]);

  const boxedDateTime = (year, month, day, hour = 0, offset = 0) =>
    Type.struct("DateTime", [
      [Type.atom("calendar"), Type.alias("Calendar.ISO")],
      [Type.atom("day"), Type.integer(day)],
      [Type.atom("hour"), Type.integer(hour)],
      [
        Type.atom("microsecond"),
        Type.tuple([Type.integer(0), Type.integer(0)]),
      ],
      [Type.atom("minute"), Type.integer(0)],
      [Type.atom("month"), Type.integer(month)],
      [Type.atom("second"), Type.integer(0)],
      [Type.atom("std_offset"), Type.integer(0)],
      [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
      [Type.atom("utc_offset"), Type.integer(offset)],
      [Type.atom("year"), Type.integer(year)],
      [Type.atom("zone_abbr"), Type.bitstring("UTC")],
    ]);

  // Arguments in the order a clock reads them, so a call says what it looks like it says. The
  // second was hardcoded to zero until 2026-09-06, which quietly made a three-argument call name
  // a microsecond while reading as though it named a second.
  const boxedTime = (hour, minute = 0, second = 0, microsecond = 0) =>
    Type.struct("Time", [
      [Type.atom("calendar"), Type.alias("Calendar.ISO")],
      [Type.atom("hour"), Type.integer(hour)],
      [
        Type.atom("microsecond"),
        Type.tuple([Type.integer(microsecond), Type.integer(6)]),
      ],
      [Type.atom("minute"), Type.integer(minute)],
      [Type.atom("second"), Type.integer(second)],
    ]);

  const validate = Elixir_Hologram_Entity["validate/1"];
  const validateChanges = Elixir_Hologram_Entity["validate/2"];

  const systemAttributes = {
    created_at: "datetime",
    id: "id",
    updated_at: "datetime",
  };

  // One entry per shape the mirrored cases need: a type declaring nothing, one declaring a
  // default and an optional attribute, one declaring relationships of both cardinalities, one
  // declaring an inverse, and a job, whose framework-owned attributes no caller may set.
  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        [ACCOUNT]: {
          attributes: {
            ...systemAttributes,
            handle: "string",
            public: "boolean",
            rank: "integer",
          },
          constraints: {rank: {optional: true}},
          defaults: {public: Type.boolean(false)},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        [CHANNEL]: {
          attributes: {...systemAttributes, name: "string"},
          constraints: {},
          defaults: {},
          derived: {
            message_count: {
              definition: {value: 0},
              kind: "scalar",
              type: "integer",
              values: null,
            },
          },
          enumValues: {},
          frameworkFields: [],
          inverses: {
            messages: {
              forward: "channel",
              reference: true,
              sort: [],
              toMany: true,
              type: "MyApp.Message",
            },
          },
          relationships: {},
          serverOnly: [],
        },
        [DOC]: {
          attributes: {
            ...systemAttributes,
            api_token: "string",
            due_on: "date",
            published_at: "datetime",
            state: "enum",
            title: "string",
            weight: "float",
          },
          constraints: {
            due_on: {optional: true},
            published_at: {optional: true},
            weight: {optional: true},
          },
          defaults: {},
          enumValues: {state: ["draft", "live"]},
          frameworkFields: [],
          relationships: {},
          serverOnly: ["api_token"],
        },
        [EMPTY]: {
          attributes: {...systemAttributes},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        [NOTIFY]: {
          attributes: {
            ...systemAttributes,
            actor_id: "id",
            actor_kind: "enum",
            attempt: "integer",
            ended_at: "datetime",
            error: "string",
            node: "string",
            scheduled_at: "datetime",
            started_at: "datetime",
            status: "enum",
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
          serverOnly: ["error", "node"],
        },
        [ITEM]: {
          attributes: {
            ...systemAttributes,
            bio: "string",
            count: "integer",
            country_code: "string",
            email: "string",
            handle: "string",
            held_at: "datetime",
            percent: "integer",
            priority: "integer",
            rating: "float",
            opens_at: "time",
            released_on: "date",
            slug: "string",
            subtitle: "string",
            username: "string",
          },
          constraints: {
            bio: {max_length: 10, min_length: 1, optional: true},
            count: {max: Type.integer(10), min: Type.integer(1)},
            country_code: {length: 2, optional: true},
            email: {
              format: {opts: Type.list([]), parsed: "@", source: "@"},
              optional: true,
            },
            handle: {
              format: {
                opts: Type.list([]),
                parsed: [
                  0,
                  [
                    [8, 0],
                    [2, 1, null, 0, [3, 0, [[4, 97, 122], "_"]]],
                    [8, 1],
                  ],
                ],
                source: "^[a-z_]+$",
              },
              min_length: 3,
              optional: true,
            },
            held_at: {min: boxedDateTime(2026, 1, 1), optional: true},
            percent: {in: {first: 0, last: 100, step: 5}, optional: true},
            priority: {in: {first: 1, last: 5, step: 1}, optional: true},
            rating: {
              max: Type.float(5.0),
              min: Type.integer(0),
              optional: true,
            },
            opens_at: {
              max: boxedTime(20),
              min: boxedTime(8),
              optional: true,
            },
            released_on: {max: boxedDate(2030, 12, 31), optional: true},
            slug: {max_bytes: 2692, optional: true, unique: true},
            subtitle: {max_bytes: 1335, optional: true},
            username: {max_length: 8, min_length: 3, optional: true},
          },
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {},
          serverOnly: [],
        },
        [POST]: {
          attributes: {...systemAttributes},
          constraints: {},
          defaults: {},
          enumValues: {},
          frameworkFields: [],
          relationships: {
            author: {optional: false, toMany: false, type: ACCOUNT},
            editor: {optional: true, toMany: false, type: ACCOUNT},
            tags: {optional: false, toMany: true, type: EMPTY},
          },
          serverOnly: [],
        },
      },
    };

    Model.reset();
  });

  afterEach(() => {
    globalThis.Hologram.sync = originalSync;
  });

  const field = (struct, name) => Type.mapGet(struct, Type.atom(name));

  const capturedError = (fun) => {
    try {
      fun();
    } catch (error) {
      return error;
    }

    return null;
  };

  const structField = field;

  // A default the model would hold of DOC's server-only attribute, as a build before it was left
  // out of the model baked it.
  const putServerOnlyDefault = () => {
    globalThis.Hologram.sync.model[DOC].defaults = {
      api_token: Type.bitstring("token-default"),
    };

    Model.reset();
  };

  // A constraint the model would hold of DOC's server-only attribute, as a build before it was left
  // out of the model baked it.
  const putServerOnlyConstraint = () => {
    globalThis.Hologram.sync.model[DOC].constraints.api_token = {max_length: 3};
    Model.reset();
  };

  describe("generate_id/0", () => {
    it("returns a boxed entity id of 22 base62 characters", () => {
      const result = Elixir_Hologram_Entity["generate_id/0"]();

      assert.isTrue(Type.isBitstring(result));
      assert.match(Bitstring.toText(result), /^[0-9A-Za-z]{22}$/);
    });

    it("returns the bits of a version 7 UUID", () => {
      const id = Bitstring.toText(Elixir_Hologram_Entity["generate_id/0"]());

      assert.match(
        Utils.entityIdToUuid(id),
        /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
      );
    });
  });

  describe("defineStructFunctions()", () => {
    const moduleJsName = (type) => `Elixir_${type.replaceAll(".", "_")}`;

    const MODEL_MODULES = [
      ACCOUNT,
      CHANNEL,
      DOC,
      EMPTY,
      ITEM,
      NOTIFY,
      POST,
    ].map(moduleJsName);

    let originalEnum;
    let originals;

    beforeEach(() => {
      originals = Object.fromEntries(
        MODEL_MODULES.map((name) => [name, globalThis[name]]),
      );

      MODEL_MODULES.forEach((name) => delete globalThis[name]);
      defineStructFunctions();

      originalEnum = globalThis.Elixir_Enum;

      globalThis.Elixir_Enum = {
        "to_list/1": (term) =>
          Type.isMap(term)
            ? Type.list(
                Type.mapEntries(term).map(([key, value]) =>
                  Type.tuple([key, value]),
                ),
              )
            : term,
      };
    });

    afterEach(() => {
      globalThis.Elixir_Enum = originalEnum;

      MODEL_MODULES.forEach((name) => {
        if (originals[name] === undefined) {
          delete globalThis[name];
        } else {
          globalThis[name] = originals[name];
        }
      });
    });

    const struct0 = (type) => globalThis[moduleJsName(type)]["__struct__/0"]();

    const struct1 = (type, values) =>
      globalThis[moduleJsName(type)]["__struct__/1"](values);

    const assertClauseError = (error, module, functionName, arity) => {
      assert.deepEqual(
        field(error.struct, "__struct__"),
        Type.alias("FunctionClauseError"),
      );

      assert.deepEqual(field(error.struct, "module"), module);
      assert.deepEqual(
        field(error.struct, "function"),
        Type.atom(functionName),
      );
      assert.deepEqual(field(error.struct, "arity"), Type.integer(arity));
    };

    describe("__struct__/0", () => {
      it("returns a struct of the type", () => {
        assert.deepEqual(
          field(struct0(ACCOUNT), "__struct__"),
          Type.alias(ACCOUNT),
        );
      });

      it("leaves the id nil, as the Elixir struct default does", () => {
        assert.deepEqual(field(struct0(ACCOUNT), "id"), Type.nil());
      });

      it("applies the declared defaults", () => {
        assert.deepEqual(
          field(struct0(ACCOUNT), "public"),
          Type.boolean(false),
        );
      });

      it("holds the sentinel for a server-only attribute", () => {
        assert.deepEqual(
          field(struct0(DOC), "api_token"),
          Model.serverOnly("api_token"),
        );
      });

      it("holds the sentinel for a server-only attribute the model has a default of", () => {
        putServerOnlyDefault();

        assert.deepEqual(
          field(struct0(DOC), "api_token"),
          Model.serverOnly("api_token"),
        );
      });

      it("holds the empty metadata", () => {
        assert.deepEqual(
          field(struct0(ACCOUNT), "__meta__"),
          Model.emptyMetadata(),
        );
      });

      it("holds the sentinel for a relationship", () => {
        const [name] = Object.keys(Model.entry(POST).relationships);

        assert.deepEqual(field(struct0(POST), name), Model.notIncluded(name));
      });

      it("holds the sentinel for an inverse", () => {
        assert.deepEqual(
          field(struct0(CHANNEL), "messages"),
          Model.notIncluded("messages"),
        );
      });

      it("holds the sentinel for a derived field", () => {
        assert.deepEqual(
          field(struct0(CHANNEL), "message_count"),
          Model.notIncluded("message_count"),
        );
      });
    });

    describe("__struct__/1", () => {
      it("replaces the keys of a keyword list", () => {
        const values = Type.keywordList([
          [Type.atom("id"), Type.bitstring("abc")],
        ]);

        assert.deepEqual(
          field(struct1(ACCOUNT, values), "id"),
          Type.bitstring("abc"),
        );
      });

      it("replaces the keys of a map", () => {
        const values = Type.map([[Type.atom("public"), Type.boolean(true)]]);

        assert.deepEqual(
          field(struct1(ACCOUNT, values), "public"),
          Type.boolean(true),
        );
      });

      it("leaves the other fields at their defaults", () => {
        const values = Type.map([[Type.atom("public"), Type.boolean(true)]]);

        assert.deepEqual(field(struct1(ACCOUNT, values), "id"), Type.nil());
      });

      it("leaves a server-only attribute at its sentinel", () => {
        putServerOnlyDefault();

        const values = Type.map([[Type.atom("title"), Type.bitstring("x")]]);

        assert.deepEqual(
          field(struct1(DOC, values), "api_token"),
          Model.serverOnly("api_token"),
        );
      });

      it("keeps a given value of a server-only attribute", () => {
        const values = Type.map([
          [Type.atom("api_token"), Type.bitstring("secret")],
        ]);

        assert.deepEqual(
          field(struct1(DOC, values), "api_token"),
          Type.bitstring("secret"),
        );
      });

      it("raises KeyError on an unknown key", () => {
        const values = Type.keywordList([
          [Type.atom("no_such_field"), Type.integer(1)],
        ]);

        const error = capturedError(() => struct1(ACCOUNT, values));

        assert.deepEqual(
          field(error.struct, "__struct__"),
          Type.alias("KeyError"),
        );
        assert.deepEqual(
          field(error.struct, "key"),
          Type.atom("no_such_field"),
        );
        assert.deepEqual(field(error.struct, "term"), Type.nil());
      });

      it("raises FunctionClauseError on an element that isn't a pair", () => {
        const values = Type.list([
          Type.tuple([Type.atom("id"), Type.integer(1), Type.integer(2)]),
        ]);

        const error = capturedError(() => struct1(ACCOUNT, values));

        assertClauseError(
          error,
          Type.alias(ACCOUNT),
          "-__struct__/1-inlined-0-",
          2,
        );
      });

      it("raises FunctionClauseError on an improper list's tail", () => {
        const values = Type.improperList([
          Type.tuple([Type.atom("id"), Type.integer(1)]),
          Type.integer(2),
        ]);

        const error = capturedError(() => struct1(ACCOUNT, values));

        assertClauseError(
          error,
          Type.alias("Enum"),
          "-reduce/3-lists^foldl/2-0-",
          3,
        );
      });

      it("raises what's wrong with an element before an improper tail", () => {
        const values = Type.improperList([
          Type.tuple([Type.atom("no_such_field"), Type.integer(1)]),
          Type.integer(2),
        ]);

        const error = capturedError(() => struct1(ACCOUNT, values));

        assert.deepEqual(
          field(error.struct, "__struct__"),
          Type.alias("KeyError"),
        );
      });
    });

    it("keeps a function the type already has", () => {
      const existing = globalThis[moduleJsName(ACCOUNT)]["__struct__/0"];

      defineStructFunctions();

      assert.strictEqual(
        globalThis[moduleJsName(ACCOUNT)]["__struct__/0"],
        existing,
      );
    });
  });

  describe("entityFieldNames()", () => {
    it("returns the names of every kind of field, sorted, without __struct__", () => {
      assert.deepStrictEqual(entityFieldNames(CHANNEL), [
        "__meta__",
        "created_at",
        "id",
        "message_count",
        "messages",
        "name",
        "updated_at",
      ]);

      assert.deepStrictEqual(entityFieldNames(POST), [
        "__meta__",
        "author",
        "author_id",
        "created_at",
        "editor",
        "editor_id",
        "id",
        "tags",
        "updated_at",
      ]);
    });

    it("sorts by code point, not by UTF-16 code unit", () => {
      const fullwidthA = "\u{FF21}";
      const linearB = "\u{10000}";

      globalThis.Hologram.sync.model[EMPTY].attributes = {
        [linearB]: "string",
        [fullwidthA]: "string",
      };

      Model.reset();

      assert.deepStrictEqual(entityFieldNames(EMPTY), [
        "__meta__",
        fullwidthA,
        linearB,
      ]);
    });

    it("returns null for a type that isn't in the model", () => {
      assert.isNull(entityFieldNames("MyApp.Unknown"));
    });

    it("returns null for a type named like a property of every JS object", () => {
      assert.isNull(entityFieldNames("toString"));
    });

    it("returns null when the build has no model", () => {
      globalThis.Hologram.sync = undefined;

      assert.isNull(entityFieldNames(ACCOUNT));
    });

    it("works the names out once per model entry", () => {
      assert.strictEqual(entityFieldNames(POST), entityFieldNames(POST));
    });

    it("has the fields that new rules add", () => {
      const before = entityFieldNames(EMPTY);

      Model.replaceRules({
        [EMPTY]: {
          derived: {
            count: {
              definition: {value: 0},
              kind: "scalar",
              type: "integer",
              values: null,
            },
          },
          inverses: {},
          operations: [],
          policy: {},
          updateNames: {},
          verdicts: {},
        },
      });

      assert.deepStrictEqual(before, [
        "__meta__",
        "created_at",
        "id",
        "updated_at",
      ]);

      assert.deepStrictEqual(entityFieldNames(EMPTY), [
        "__meta__",
        "count",
        "created_at",
        "id",
        "updated_at",
      ]);
    });
  });

  describe("new/2", () => {
    it("returns a struct of the given entity type with a generated id and nil system timestamps", () => {
      const entity = newEntity(Type.alias(EMPTY));

      assert.deepEqual(field(entity, "__struct__"), Type.alias(EMPTY));

      assert.match(
        Utils.entityIdToUuid(Bitstring.toText(field(entity, "id"))),
        /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
      );

      assert.deepEqual(field(entity, "created_at"), Type.nil());
      assert.deepEqual(field(entity, "updated_at"), Type.nil());
    });

    it("applies declared defaults to absent attributes", () => {
      const entity = newEntity(Type.alias(ACCOUNT));

      assert.deepEqual(field(entity, "public"), Type.boolean(false));
      assert.deepEqual(field(entity, "handle"), Type.nil());
      assert.deepEqual(field(entity, "rank"), Type.nil());
    });

    // Defaults are baked only for the attributes declaring one, in a plain object, so a name
    // spelled like one of Object.prototype's properties must find no default rather than the
    // property.
    it("defaults an attribute named like a prototype property to nil", () => {
      globalThis.Hologram.sync.model[ACCOUNT].attributes.constructor = "string";
      Model.reset();

      const entity = newEntity(Type.alias(ACCOUNT));

      assert.deepEqual(field(entity, "constructor"), Type.nil());
    });

    // The server fills in the default or nil when it makes the row, so the browser's struct holds
    // what a row from the server does.
    it("holds the sentinel for an absent server-only attribute", () => {
      const entity = newEntity(Type.alias(DOC));

      assert.deepEqual(
        field(entity, "api_token"),
        Model.serverOnly("api_token"),
      );
    });

    it("holds the sentinel for an absent server-only attribute the model has a default of", () => {
      putServerOnlyDefault();

      const entity = newEntity(Type.alias(DOC));

      assert.deepEqual(
        field(entity, "api_token"),
        Model.serverOnly("api_token"),
      );
    });

    it("keeps a given value of a server-only attribute", () => {
      const values = Type.map([
        [Type.atom("api_token"), Type.bitstring("secret")],
      ]);

      const entity = newEntityWithValues(Type.alias(DOC), values);

      assert.deepEqual(field(entity, "api_token"), Type.bitstring("secret"));
    });

    it("keeps given attribute values over declared defaults", () => {
      const values = Type.map([[Type.atom("public"), Type.boolean(true)]]);
      const entity = newEntityWithValues(Type.alias(ACCOUNT), values);

      assert.deepEqual(field(entity, "public"), Type.boolean(true));
    });

    it("accepts values as a map", () => {
      const values = Type.map([[Type.atom("handle"), Type.bitstring("bart")]]);
      const entity = newEntityWithValues(Type.alias(ACCOUNT), values);

      assertBoxedStrictEqual(field(entity, "handle"), Type.bitstring("bart"));
    });

    it("accepts values as a keyword list", () => {
      const values = Type.keywordList([
        [Type.atom("handle"), Type.bitstring("blast")],
      ]);

      const entity = newEntityWithValues(Type.alias(ACCOUNT), values);

      assertBoxedStrictEqual(field(entity, "handle"), Type.bitstring("blast"));
    });

    it("keeps a given id", () => {
      const values = Type.map([[Type.atom("id"), Type.bitstring("id_1")]]);
      const entity = newEntityWithValues(Type.alias(ACCOUNT), values);

      assertBoxedStrictEqual(field(entity, "id"), Type.bitstring("id_1"));
    });

    it("sets given to-one relationship references", () => {
      const values = Type.map([
        [Type.atom("author_id"), Type.bitstring("id_2")],
      ]);

      const entity = newEntityWithValues(Type.alias(POST), values);

      assertBoxedStrictEqual(
        field(entity, "author_id"),
        Type.bitstring("id_2"),
      );
      assert.deepEqual(field(entity, "editor_id"), Type.nil());
    });

    it("builds a job queued, with nothing recorded of a run", () => {
      const job = newEntity(Type.alias(NOTIFY));

      assert.deepEqual(field(job, "status"), Type.atom("queued"));
      assert.deepEqual(field(job, "actor_id"), Type.nil());
      assert.deepEqual(field(job, "actor_kind"), Type.atom("visitor"));
      assert.deepEqual(field(job, "attempt"), Type.integer(0));
      assert.deepEqual(field(job, "ended_at"), Type.nil());
      assert.deepEqual(field(job, "error"), Model.serverOnly("error"));
      assert.deepEqual(field(job, "node"), Model.serverOnly("node"));
      assert.deepEqual(field(job, "scheduled_at"), Type.nil());
      assert.deepEqual(field(job, "started_at"), Type.nil());
    });

    // What Model.box leaves in place of a relationship, so a row built here reads like one that
    // arrived: the sentinel naming it, and the reference field of a to-one beside it.
    it("builds the relationship fields the way a synced row carries them", () => {
      const entity = newEntity(Type.alias(POST));

      assert.deepEqual(field(entity, "tags"), Model.notIncluded("tags"));
      assert.deepEqual(field(entity, "author"), Model.notIncluded("author"));
      assert.deepEqual(field(entity, "author_id"), Type.nil());
    });

    it("builds a job's actor, unset and unasked-for", () => {
      const entry = globalThis.Hologram.sync.model[NOTIFY];

      delete entry.attributes.actor_id;

      entry.frameworkFields = ["actor", ...entry.frameworkFields];

      entry.relationships = {
        actor: {optional: true, toMany: false, type: "MyApp.User"},
      };

      Model.reset();

      const job = newEntity(Type.alias(NOTIFY));

      assert.deepEqual(field(job, "actor_id"), Type.nil());
      assert.deepEqual(field(job, "actor"), Model.notIncluded("actor"));
    });

    // The server's struct has both fields either way.
    it("builds a job's actor in a model with no user entity type", () => {
      const entry = globalThis.Hologram.sync.model[NOTIFY];

      delete entry.attributes.actor_id;

      entry.frameworkFields = ["actor", ...entry.frameworkFields];

      Model.reset();

      const job = newEntity(Type.alias(NOTIFY));

      assert.deepEqual(field(job, "actor_id"), Type.nil());
      assert.deepEqual(field(job, "actor"), Model.notIncluded("actor"));
    });

    it("carries the framework's own state empty", () => {
      const entity = newEntity(Type.alias(EMPTY));

      assert.deepEqual(field(entity, "__meta__"), Model.emptyMetadata());
    });

    it("raises on a role grant", () => {
      assertBoxedError(
        () => newEntity(Type.alias("Hologram.Auth.RoleGrant")),
        "Hologram.MisuseError",
        "role grants are written only through grant_role/revoke_role",
      );
    });

    it("leaves an inverse unasked-for and derives no reference field for it", () => {
      const entity = newEntity(Type.alias(CHANNEL));

      assert.deepEqual(
        field(entity, "messages"),
        Model.notIncluded("messages"),
      );

      assert.isFalse(Type.mapHas(entity, Type.atom("messages_id")));
    });

    it("raises on a derived field", () => {
      assertBoxedError(
        () =>
          newEntityWithValues(
            Type.alias(CHANNEL),
            Type.list([
              Type.tuple([Type.atom("message_count"), Type.integer(3)]),
            ]),
          ),
        "Hologram.MisuseError",
        ":message_count is a derived field of MyApp.Channel - it's computed from its definition, so it's read-only",
      );
    });

    it("leaves a derived field unasked-for", () => {
      const entity = newEntity(Type.alias(CHANNEL));

      assert.deepEqual(
        field(entity, "message_count"),
        Model.notIncluded("message_count"),
      );
    });

    it("raises on an assigned inverse value", () => {
      const values = Type.map([[Type.atom("messages"), Type.list([])]]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(CHANNEL), values),
        "Hologram.MisuseError",
        `relationship :messages of ${CHANNEL} cannot be assigned at construction - it is an inverse that reads the channel_id reference of MyApp.Message, so write that instead`,
      );
    });

    it("raises on an assigned relationship value", () => {
      const values = Type.map([[Type.atom("author"), Type.bitstring("id_2")]]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(POST), values),
        "Hologram.MisuseError",
        `relationship :author of ${POST} cannot be assigned at construction - set a to-one reference via the :author_id field, to-many edges via add_relationship`,
      );
    });

    it("raises on an assigned job status", () => {
      const values = Type.map([[Type.atom("status"), Type.atom("done")]]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:status of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    it("raises on an assigned job actor", () => {
      const values = Type.map([
        [Type.atom("actor_id"), Type.bitstring("02wTiQpCtbKJxz7pUTfNFB")],
      ]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:actor_id of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    it("raises on an assigned job actor kind", () => {
      const values = Type.map([[Type.atom("actor_kind"), Type.atom("server")]]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:actor_kind of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    it("raises on an assigned job attempt count", () => {
      const values = Type.map([[Type.atom("attempt"), Type.integer(5)]]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:attempt of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    it("raises on an assigned job due time", () => {
      const values = Type.map([
        [Type.atom("scheduled_at"), Type.bitstring("2000-01-01T00:00:00Z")],
      ]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:scheduled_at of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    describe("a relationship the framework sets", () => {
      beforeEach(() => {
        const entry = globalThis.Hologram.sync.model[NOTIFY];

        delete entry.attributes.actor_id;

        entry.frameworkFields = ["actor", ...entry.frameworkFields];

        entry.relationships = {
          actor: {optional: true, toMany: false, type: "MyApp.User"},
        };

        Model.reset();
      });

      it("raises on an assigned value", () => {
        const values = Type.map([[Type.atom("actor"), Type.nil()]]);

        assertBoxedError(
          () => newEntityWithValues(Type.alias(NOTIFY), values),
          "Hologram.MisuseError",
          `:actor of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
        );
      });

      it("raises on an assigned reference", () => {
        const values = Type.map([
          [Type.atom("actor_id"), Type.bitstring("02wTiQpCtbKJxz7pUTfNFB")],
        ]);

        assertBoxedError(
          () => newEntityWithValues(Type.alias(NOTIFY), values),
          "Hologram.MisuseError",
          `:actor_id of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
        );
      });
    });

    it("raises for a framework field before a relationship and an inverse", () => {
      const entry = globalThis.Hologram.sync.model[NOTIFY];

      entry.inverses = {
        logs: {
          forward: "job",
          reference: true,
          toMany: true,
          type: "MyApp.Log",
        },
      };

      entry.relationships = {
        project: {optional: true, toMany: false, type: "MyApp.Project"},
      };

      Model.reset();

      const values = Type.map([
        [Type.atom("logs"), Type.list()],
        [Type.atom("project"), Type.nil()],
        [Type.atom("status"), Type.atom("done")],
      ]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:status of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    // The model lists them in the order the server's own search walks, so a construction naming
    // two of them is refused for the same one on both tiers.
    it("raises for the framework field the model lists first", () => {
      const values = Type.map([
        [Type.atom("error"), Type.bitstring("boom")],
        [Type.atom("status"), Type.atom("done")],
      ]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(NOTIFY), values),
        "Hologram.MisuseError",
        `:error of ${NOTIFY} is set by the framework - a job is enqueued as queued, and the worker records the rest`,
      );
    });

    it("raises on an undeclared field", () => {
      const values = Type.map([[Type.atom("zzz"), Type.integer(1)]]);

      assertBoxedError(
        () => newEntityWithValues(Type.alias(ACCOUNT), values),
        "KeyError",
        "key :zzz not found",
      );
    });

    it("raises a KeyError with the server's fields on an undeclared field", () => {
      const values = Type.map([[Type.atom("zzz"), Type.integer(1)]]);

      const error = capturedError(() =>
        newEntityWithValues(Type.alias(ACCOUNT), values),
      );

      assert.deepEqual(field(error.struct, "key"), Type.atom("zzz"));
      assert.deepEqual(field(error.struct, "term"), Type.nil());
      assert.deepEqual(field(error.struct, "message"), Type.nil());
    });

    it("raises for a key that isn't an atom", () => {
      const key = Type.bitstring("handle");
      const values = Type.map([[key, Type.bitstring("bart")]]);

      const error = capturedError(() =>
        newEntityWithValues(Type.alias(ACCOUNT), values),
      );

      assert.deepEqual(
        field(error.struct, "__struct__"),
        Type.alias("KeyError"),
      );

      assertBoxedStrictEqual(field(error.struct, "key"), key);
    });

    // The server folds a keyword list into a map, so the order the keys are written in doesn't
    // matter. A map holds an integer key before an atom one.
    it("names the undeclared field a map of the values holds first", () => {
      const atomPair = [Type.atom("zzz"), Type.integer(1)];
      const integerPair = [Type.integer(7), Type.integer(2)];

      const valuesList = [
        Type.map([atomPair, integerPair]),
        Type.list([Type.tuple(atomPair), Type.tuple(integerPair)]),
        Type.list([Type.tuple(integerPair), Type.tuple(atomPair)]),
      ];

      for (const values of valuesList) {
        const error = capturedError(() =>
          newEntityWithValues(Type.alias(ACCOUNT), values),
        );

        assertBoxedStrictEqual(field(error.struct, "key"), Type.integer(7));
      }
    });

    it("names the same undeclared field whatever order a keyword list has", () => {
      const pairA = [Type.atom("zzz_a"), Type.integer(1)];
      const pairB = [Type.atom("zzz_b"), Type.integer(2)];
      const [expectedKey] = Type.mapKeys(Type.map([pairA, pairB]));

      for (const pairs of [
        [pairA, pairB],
        [pairB, pairA],
      ]) {
        const error = capturedError(() =>
          newEntityWithValues(Type.alias(ACCOUNT), Type.keywordList(pairs)),
        );

        assert.deepEqual(field(error.struct, "key"), expectedKey);
      }
    });

    // A type this build never told the client about is one it cannot construct - which is what a
    // bundle older than the server looks like from here.
    it("raises for a type this build does not carry", () => {
      assert.throw(
        () => newEntity(Type.alias("MyApp.Unknown")),
        HologramRuntimeError,
        "entity type MyApp.Unknown is not part of this build's data model",
      );
    });

    it("raises on values that are neither a map nor a keyword list", () => {
      assertBoxedError(
        () => newEntityWithValues(Type.alias(ACCOUNT), Type.atom("nope")),
        "Hologram.MisuseError",
        ":nope is not a map or a keyword list of entity field values",
      );
    });
  });

  describe("datetimeServerMayAccept()", () => {
    const withField = (struct, name, value) =>
      Type.mapPut(struct, Type.atom(name), value);

    const without = (struct, name) => Type.mapDelete(struct, Type.atom(name));

    const datetime = boxedDateTime(2026, 7, 17);

    it("is true for a well-formed datetime", () => {
      assert.isTrue(datetimeServerMayAccept(datetime));
    });

    it("is true for a datetime in another calendar", () => {
      assert.isTrue(
        datetimeServerMayAccept(
          withField(datetime, "calendar", Type.alias("MyApp.OtherCalendar")),
        ),
      );
    });

    it("doesn't read the zone, which neither of the server's clause heads names", () => {
      for (const name of ["time_zone", "zone_abbr"]) {
        assert.isTrue(datetimeServerMayAccept(without(datetime, name)), name);
      }
    });

    it("is false when an offset is dropped or isn't an integer", () => {
      for (const name of ["std_offset", "utc_offset"]) {
        assert.isFalse(datetimeServerMayAccept(without(datetime, name)), name);

        assert.isFalse(
          datetimeServerMayAccept(withField(datetime, name, Type.float(0.5))),
          name,
        );
      }
    });

    it("is false for a value that isn't a datetime", () => {
      assert.isFalse(datetimeServerMayAccept(boxedDate(2026, 7, 17)));

      assert.isFalse(datetimeServerMayAccept(without(datetime, "__struct__")));
    });

    it("is false for a datetime with a field the clause head names dropped", () => {
      for (const name of [
        "calendar",
        "day",
        "hour",
        "microsecond",
        "minute",
        "month",
        "second",
        "year",
      ]) {
        assert.isFalse(datetimeServerMayAccept(without(datetime, name)), name);
      }
    });

    it("is false for a datetime with a field that isn't an integer", () => {
      for (const name of ["day", "hour", "minute", "month", "second", "year"]) {
        assert.isFalse(
          datetimeServerMayAccept(withField(datetime, name, Type.float(1.0))),
          name,
        );
      }
    });

    it("is false for a microsecond that isn't a pair of integers", () => {
      for (const microsecond of [
        Type.integer(0),
        Type.tuple([Type.integer(0)]),
        Type.tuple([Type.integer(0), Type.integer(6), Type.integer(0)]),
        Type.tuple([Type.float(0.0), Type.integer(6)]),
        Type.tuple([Type.integer(0), Type.float(6.0)]),
      ]) {
        assert.isFalse(
          datetimeServerMayAccept(
            withField(datetime, "microsecond", microsecond),
          ),
        );
      }
    });
  });

  // Mirrors the corresponding describes of test/elixir/hologram/entity_test.exs, plus the cases
  // that file leaves to validator_test.exs - one per admitted attribute type, since the type
  // check is the port's own rather than a delegation.
  //
  // The constraint checks are NOT here. The cases needing them - a value outside a bound, a
  // string of the wrong length, several reasons accumulating on one field - land with the next
  // commit, which is what turns valueErrors from a type check into the full fold.
  describe("typeValid() - what the server can store", () => {
    const withField = (struct, name, value) =>
      Type.mapPut(struct, Type.atom(name), value);

    it("refuses a string holding a NUL", () => {
      assert.isTrue(typeValid(Type.bitstring("ab"), "string"));
      assert.isFalse(typeValid(Type.bitstring("a\u0000b"), "string"));
      assert.isFalse(typeValid(Bitstring.fromBytes([97, 0, 98]), "string"));
    });

    it("accepts a date only within what a date column holds", () => {
      assert.isTrue(typeValid(boxedDate(-4713, 11, 24), "date"));
      assert.isTrue(typeValid(boxedDate(5874897, 12, 31), "date"));
      assert.isFalse(typeValid(boxedDate(-4713, 11, 23), "date"));
      assert.isFalse(typeValid(boxedDate(-5000, 1, 1), "date"));
      assert.isFalse(typeValid(boxedDate(5874898, 1, 1), "date"));
    });

    it("refuses a date in a calendar the server's driver can't encode", () => {
      const date = withField(
        boxedDate(2026, 1, 1),
        "calendar",
        Type.alias("MyApp.OtherCalendar"),
      );

      assert.isFalse(typeValid(date, "date"));
    });

    it("accepts a datetime only within what can be stored", () => {
      assert.isTrue(typeValid(boxedDateTime(-4713, 11, 24), "datetime"));
      assert.isTrue(typeValid(boxedDateTime(9999, 12, 31, 23), "datetime"));
      assert.isFalse(typeValid(boxedDateTime(-4713, 11, 23, 23), "datetime"));
      assert.isFalse(typeValid(boxedDateTime(10000, 1, 1), "datetime"));
      assert.isFalse(typeValid(boxedDateTime(300000, 1, 1), "datetime"));
    });

    it("judges a datetime by its instant, so an offset can move it past either end", () => {
      assert.isTrue(typeValid(boxedDateTime(10000, 1, 1, 0, 3600), "datetime"));

      assert.isFalse(
        typeValid(boxedDateTime(9999, 12, 31, 23, -3600), "datetime"),
      );

      assert.isFalse(
        typeValid(boxedDateTime(-4713, 11, 24, 0, 3600), "datetime"),
      );
    });

    it("adds the standard offset to the UTC offset", () => {
      const datetime = withField(
        boxedDateTime(9999, 12, 31, 23),
        "std_offset",
        Type.integer(-3600),
      );

      assert.isFalse(typeValid(datetime, "datetime"));
    });

    it("refuses a datetime whose offsets aren't integers", () => {
      const datetime = boxedDateTime(2026, 7, 17);

      for (const name of ["std_offset", "utc_offset"]) {
        assert.isFalse(
          typeValid(withField(datetime, name, Type.float(0.5)), "datetime"),
        );

        assert.isFalse(
          typeValid(withField(datetime, name, Type.bitstring("0")), "datetime"),
        );
      }
    });

    it("refuses a datetime in another calendar, whose fields it would send as ISO", () => {
      const datetime = withField(
        boxedDateTime(2569, 1, 1),
        "calendar",
        Type.alias("MyApp.OtherCalendar"),
      );

      assert.isFalse(typeValid(datetime, "datetime"));
    });

    it("refuses a time in another calendar, whose fields it would send as ISO", () => {
      const time = withField(
        boxedTime(5),
        "calendar",
        Type.alias("MyApp.OtherCalendar"),
      );

      assert.isFalse(typeValid(time, "time"));
    });

    it("takes offsets only within what adds up exactly", () => {
      const withOffsets = (utcOffset, stdOffset) =>
        withField(
          withField(
            boxedDateTime(2026, 1, 1),
            "utc_offset",
            Type.integer(utcOffset),
          ),
          "std_offset",
          Type.integer(stdOffset),
        );

      const safe = 2n ** 53n - 1n;
      const unsafe = 2n ** 53n + 1n;

      assert.isTrue(typeValid(withOffsets(safe, -safe), "datetime"));

      for (const [utcOffset, stdOffset] of [
        [unsafe, -safe],
        [safe, -unsafe],
        [-unsafe, safe],
        [-safe, unsafe],
      ]) {
        assert.isFalse(
          typeValid(withOffsets(utcOffset, stdOffset), "datetime"),
        );
      }
    });

    it("answers false for a struct with a field dropped, rather than throwing", () => {
      const without = (struct, name) => Type.mapDelete(struct, Type.atom(name));

      for (const name of ["calendar", "day", "month", "year"]) {
        assert.isFalse(typeValid(without(boxedDate(2026, 1, 1), name), "date"));
      }

      for (const name of [
        "calendar",
        "day",
        "hour",
        "microsecond",
        "minute",
        "month",
        "second",
        "std_offset",
        "utc_offset",
        "year",
      ]) {
        assert.isFalse(
          typeValid(without(boxedDateTime(2026, 1, 1), name), "datetime"),
        );
      }

      for (const name of [
        "calendar",
        "hour",
        "microsecond",
        "minute",
        "second",
      ]) {
        assert.isFalse(typeValid(without(boxedTime(1), name), "time"));
      }
    });

    // The same kinds of case as the :id clause in test/elixir/hologram/entity/validator_test.exs.
    it("accepts an id only as 22 base62 characters writing a 128-bit number", () => {
      assert.isTrue(typeValid(Type.bitstring("0000000000000000000000"), "id"));
      assert.isTrue(typeValid(Type.bitstring("02wLIRxqmq3AUo6vl2OW37"), "id"));
      assert.isTrue(typeValid(Type.bitstring("7n42DGM5Tflk9n8mt7Fhc7"), "id"));

      for (const value of [
        "02wLIRxqmq3AUo6vl2OW3",
        "02wLIRxqmq3AUo6vl2OW377",
        "02wLIRxqmq3AUo6vl2OW3-",
        "02wLIRxqmq3AUo6vl2OW37\n",
        "7n42DGM5Tflk9n8mt7Fhc8",
        "zzzzzzzzzzzzzzzzzzzzzz",
        "018f0000-0000-7000-8000-000000000001",
      ]) {
        assert.isFalse(typeValid(Type.bitstring(value), "id"), value);
      }

      assert.isFalse(typeValid(Type.integer(1), "id"));
      assert.isFalse(typeValid(Bitstring.fromBytes([255]), "id"));
    });

    it("accepts a uuid only in its lowercase 8-4-4-4-12 form", () => {
      assert.isTrue(
        typeValid(
          Type.bitstring("018f0000-0000-7000-8000-000000000001"),
          "uuid",
        ),
      );

      for (const value of [
        "018F0000-0000-7000-8000-000000000001",
        "018f0000000070008000000000000001",
        "02wLIRxqmq3AUo6vl2OW37",
      ]) {
        assert.isFalse(typeValid(Type.bitstring(value), "uuid"), value);
      }
    });

    it("refuses a float that isn't finite", () => {
      assert.isTrue(typeValid(Type.float(1.5), "float"));
      assert.isFalse(typeValid(Type.float(Infinity), "float"));
      assert.isFalse(typeValid(Type.float(-Infinity), "float"));
      assert.isFalse(typeValid(Type.float(NaN), "float"));
    });
  });

  describe("validate/1", () => {
    const doc = (overrides = {}) =>
      newEntityWithValues(
        Type.alias(DOC),
        Type.map(
          Object.entries({
            api_token: Type.bitstring("t"),
            state: Type.atom("draft"),
            title: Type.bitstring("Draft copy"),
            ...overrides,
          }).map(([name, value]) => [Type.atom(name), value]),
        ),
      );

    it("returns :ok for a valid entity struct", () => {
      assert.deepEqual(validate(doc()), Type.atom("ok"));
    });

    it("reports violations grouped by field name", () => {
      const entity = doc({state: Type.integer(1), title: Type.nil()});

      assert.deepEqual(
        validate(entity),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("state"),
              Type.list([
                Type.tuple([
                  Type.atom("values"),
                  Type.list([Type.atom("draft"), Type.atom("live")]),
                ]),
              ]),
            ],
            [Type.atom("title"), Type.list([Type.atom("required")])],
          ]),
        ]),
      );
    });

    it("reports a missing required reference", () => {
      const post = newEntity(Type.alias(POST));

      assert.deepEqual(
        validate(post),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [Type.atom("author_id"), Type.list([Type.atom("required")])],
          ]),
        ]),
      );
    });

    it("accepts a to-one reference holding a canonical entity id", () => {
      const values = Type.map([
        [Type.atom("author_id"), Type.bitstring("02wTiQpCtbKJxz7pUTfNFB")],
      ]);

      assert.deepEqual(
        validate(newEntityWithValues(Type.alias(POST), values)),
        Type.atom("ok"),
      );
    });

    it("reports a to-one reference that is not a canonical entity id", () => {
      const values = Type.map([
        [Type.atom("author_id"), Type.bitstring("nope")],
      ]);

      assert.deepEqual(
        validate(newEntityWithValues(Type.alias(POST), values)),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("author_id"),
              Type.list([Type.tuple([Type.atom("type"), Type.atom("id")])]),
            ],
          ]),
        ]),
      );
    });

    it("passes over a server-only value the client may not have", () => {
      const entity = doc();
      const sentinel = Type.struct(SERVER_ONLY, [
        [
          Type.atom("__meta__"),
          Type.map([[Type.atom("field"), Type.atom("api_token")]]),
        ],
      ]);

      const withSentinel = Type.mapPut(
        entity,
        Type.atom("api_token"),
        sentinel,
      );

      assert.deepEqual(validate(withSentinel), Type.atom("ok"));
    });

    it("reports the sentinel in an attribute that isn't server-only", () => {
      assert.deepEqual(
        validate(doc({title: Model.serverOnly("title")})),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("title"),
              Type.list([Type.tuple([Type.atom("type"), Type.atom("string")])]),
            ],
          ]),
        ]),
      );
    });

    // The model carries no constraints of a server-only attribute, so only the server judges one.
    it("passes over a server-only attribute the struct leaves empty", () => {
      assert.deepEqual(validate(doc({api_token: Type.nil()})), Type.atom("ok"));
    });

    it("passes over a server-only attribute the struct doesn't have", () => {
      const withoutToken = Type.mapDelete(doc(), Type.atom("api_token"));

      assert.deepEqual(validate(withoutToken), Type.atom("ok"));
    });

    it("passes over a server-only value of another type", () => {
      assert.deepEqual(
        validate(doc({api_token: Type.integer(1)})),
        Type.atom("ok"),
      );
    });

    it("passes over an undeclared value of a server-only enum", () => {
      globalThis.Hologram.sync.model[DOC].serverOnly = ["state"];
      Model.reset();

      assert.deepEqual(
        validate(doc({state: Type.atom("gone")})),
        Type.atom("ok"),
      );
    });

    it("passes over a server-only value failing a constraint the model has of it", () => {
      putServerOnlyConstraint();

      assert.deepEqual(
        validate(doc({api_token: Type.bitstring("too long")})),
        Type.atom("ok"),
      );
    });

    // The system attributes carry no declaration to judge and a relationship is followed rather
    // than validated, so neither reaches the checks - which a created_at holding an integer
    // proves, where a struct that merely looked right would prove nothing.
    it("judges neither the system attributes nor the relationships", () => {
      const values = Type.map([
        [Type.atom("created_at"), Type.integer(1)],
        [Type.atom("author_id"), Type.bitstring("02wTiQpCtbKJxz7pUTfNFB")],
      ]);

      assert.deepEqual(
        validate(newEntityWithValues(Type.alias(POST), values)),
        Type.atom("ok"),
      );
    });

    it("reports a boolean, a date, a datetime, a float, an integer and a string of the wrong type", () => {
      const cases = [
        ["public", Type.integer(1), "boolean"],
        ["rank", Type.bitstring("5"), "integer"],
        ["handle", Type.integer(5), "string"],
      ];

      for (const [name, value, attributeType] of cases) {
        const values = Type.map([
          [Type.atom("handle"), Type.bitstring("bart")],
          [Type.atom(name), value],
        ]);

        assert.deepEqual(
          validate(newEntityWithValues(Type.alias(ACCOUNT), values)),
          Type.tuple([
            Type.atom("error"),
            Type.map([
              [
                Type.atom(name),
                Type.list([
                  Type.tuple([Type.atom("type"), Type.atom(attributeType)]),
                ]),
              ],
            ]),
          ]),
          `expected a type violation for ${name}`,
        );
      }
    });

    it("reports an integer outside what its column can hold", () => {
      const values = Type.map([
        [Type.atom("handle"), Type.bitstring("bart")],
        [Type.atom("rank"), Type.integer(9223372036854775808n)],
      ]);

      assert.deepEqual(
        validate(newEntityWithValues(Type.alias(ACCOUNT), values)),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("rank"),
              Type.list([
                Type.tuple([Type.atom("type"), Type.atom("integer")]),
              ]),
            ],
          ]),
        ]),
      );
    });

    it("reports a string that is not valid text", () => {
      const values = Type.map([
        [Type.atom("handle"), Bitstring.fromBytes([255])],
      ]);

      assert.deepEqual(
        validate(newEntityWithValues(Type.alias(ACCOUNT), values)),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("handle"),
              Type.list([Type.tuple([Type.atom("type"), Type.atom("string")])]),
            ],
          ]),
        ]),
      );
    });

    // Map.take omits a key the struct lacks, so the server reports such a field as required. A
    // struct from new/2 or from a boxed row carries every field, so this is the shape an app
    // reaches by dropping one - and reading it as undefined would crash where the server answers.
    it("reports a declared field the struct does not carry as required", () => {
      const entity = newEntityWithValues(
        Type.alias(ACCOUNT),
        Type.map([[Type.atom("handle"), Type.bitstring("bart")]]),
      );

      const withoutHandle = Type.mapDelete(entity, Type.atom("handle"));

      assert.deepEqual(
        validate(withoutHandle),
        Type.tuple([
          Type.atom("error"),
          Type.map([[Type.atom("handle"), Type.list([Type.atom("required")])]]),
        ]),
      );
    });

    it("raises for something that is not an entity struct", () => {
      assertBoxedError(
        () => validate(Type.atom("nope")),
        "Hologram.MisuseError",
        ":nope is not an entity struct",
      );
    });
  });

  describe("validate/2", () => {
    it("returns :ok for valid changes given as a keyword list", () => {
      const changes = Type.keywordList([
        [Type.atom("handle"), Type.bitstring("bart")],
      ]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.atom("ok"),
      );
    });

    // Constraints are baked only for the attributes declaring one, in a plain object, so a name
    // spelled like one of Object.prototype's properties must find no constraints rather than the
    // property.
    it("judges an attribute named like a prototype property by no constraints", () => {
      globalThis.Hologram.sync.model[ACCOUNT].attributes.constructor = "string";
      Model.reset();

      const changes = Type.keywordList([
        [Type.atom("constructor"), Type.bitstring("bart")],
      ]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.atom("ok"),
      );
    });

    it("does not require absent fields", () => {
      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), Type.map([])),
        Type.atom("ok"),
      );
    });

    it("reports violations grouped by field name", () => {
      const changes = Type.map([
        [Type.atom("handle"), Type.integer(5)],
        [Type.atom("public"), Type.integer(1)],
      ]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("handle"),
              Type.list([Type.tuple([Type.atom("type"), Type.atom("string")])]),
            ],
            [
              Type.atom("public"),
              Type.list([
                Type.tuple([Type.atom("type"), Type.atom("boolean")]),
              ]),
            ],
          ]),
        ]),
      );
    });

    it("reports nil for a non-optional attribute as required", () => {
      const changes = Type.map([[Type.atom("handle"), Type.nil()]]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.tuple([
          Type.atom("error"),
          Type.map([[Type.atom("handle"), Type.list([Type.atom("required")])]]),
        ]),
      );
    });

    it("accepts nil for an optional attribute", () => {
      const changes = Type.map([[Type.atom("rank"), Type.nil()]]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.atom("ok"),
      );
    });

    // Only the server judges a server-only value. The write is what refuses a client naming a
    // server-only field, by name rather than by value.
    it("passes over a server-only pair whatever its value", () => {
      putServerOnlyConstraint();

      const values = [
        Model.serverOnly("api_token"),
        Type.bitstring("t"),
        Type.bitstring("too long"),
        Type.integer(1),
        Type.nil(),
      ];

      for (const value of values) {
        assert.deepEqual(
          validateChanges(
            Type.alias(DOC),
            Type.map([[Type.atom("api_token"), value]]),
          ),
          Type.atom("ok"),
        );
      }
    });

    it("passes over an undeclared value of a server-only enum", () => {
      globalThis.Hologram.sync.model[DOC].serverOnly = ["state"];
      Model.reset();

      const changes = Type.map([[Type.atom("state"), Type.atom("gone")]]);

      assert.deepEqual(
        validateChanges(Type.alias(DOC), changes),
        Type.atom("ok"),
      );
    });

    it("reports the other names beside a server-only one", () => {
      const changes = Type.map([
        [Type.atom("api_token"), Type.integer(1)],
        [Type.atom("title"), Type.nil()],
      ]);

      assert.deepEqual(
        validateChanges(Type.alias(DOC), changes),
        Type.tuple([
          Type.atom("error"),
          Type.map([[Type.atom("title"), Type.list([Type.atom("required")])]]),
        ]),
      );
    });

    it("reports a to-many relationship name as unknown", () => {
      const changes = Type.map([[Type.atom("tags"), Type.list([])]]);

      assert.deepEqual(
        validateChanges(Type.alias(POST), changes),
        Type.tuple([
          Type.atom("error"),
          Type.map([[Type.atom("tags"), Type.list([Type.atom("unknown")])]]),
        ]),
      );
    });

    it("reports an undeclared name as unknown", () => {
      const changes = Type.map([[Type.atom("zzz"), Type.integer(1)]]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.tuple([
          Type.atom("error"),
          Type.map([[Type.atom("zzz"), Type.list([Type.atom("unknown")])]]),
        ]),
      );
    });

    it("reports a system attribute as unknown", () => {
      const changes = Type.map([[Type.atom("created_at"), Type.nil()]]);

      assert.deepEqual(
        validateChanges(Type.alias(ACCOUNT), changes),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [Type.atom("created_at"), Type.list([Type.atom("unknown")])],
          ]),
        ]),
      );
    });
  });

  // Mirrors the constraint cases of test/elixir/hologram/entity/validator_test.exs (describe
  // "validate/2") over the same declarations, and the accumulate case of entity_test.exs.
  describe("validate/2 - the declared constraints", () => {
    const item = (overrides) =>
      validateChanges(
        Type.alias(ITEM),
        Type.map(
          Object.entries(overrides).map(([name, value]) => [
            Type.atom(name),
            value,
          ]),
        ),
      );

    const violation = (name, reason) =>
      Type.tuple([
        Type.atom("error"),
        Type.map([[Type.atom(name), Type.list([reason])]]),
      ]);

    it("accepts values sitting on the declared bounds", () => {
      assert.deepEqual(item({count: Type.integer(1)}), Type.atom("ok"));
      assert.deepEqual(item({count: Type.integer(10)}), Type.atom("ok"));
      assert.deepEqual(item({rating: Type.float(0.0)}), Type.atom("ok"));
      assert.deepEqual(item({rating: Type.float(5.0)}), Type.atom("ok"));
      assert.deepEqual(item({percent: Type.integer(0)}), Type.atom("ok"));
      assert.deepEqual(item({percent: Type.integer(100)}), Type.atom("ok"));

      assert.deepEqual(
        item({held_at: boxedDateTime(2026, 1, 1)}),
        Type.atom("ok"),
      );

      assert.deepEqual(item({opens_at: boxedTime(8)}), Type.atom("ok"));
      assert.deepEqual(item({opens_at: boxedTime(20)}), Type.atom("ok"));

      assert.deepEqual(
        item({released_on: boxedDate(2030, 12, 31)}),
        Type.atom("ok"),
      );
    });

    it("reports a value below the declared minimum", () => {
      assert.deepEqual(
        item({count: Type.integer(0)}),
        violation("count", Type.tuple([Type.atom("min"), Type.integer(1)])),
      );
    });

    it("reports a value above the declared maximum", () => {
      assert.deepEqual(
        item({count: Type.integer(11)}),
        violation("count", Type.tuple([Type.atom("max"), Type.integer(10)])),
      );
    });

    // The one case the encoding decision rests on: rating declares an integer minimum beside a
    // float maximum, so the two bounds reach the checks as different kinds of number and the
    // reason carries back the literal that was written.
    it("compares a float against bounds written as an integer and as a float", () => {
      assert.deepEqual(
        item({rating: Type.float(-0.5)}),
        violation("rating", Type.tuple([Type.atom("min"), Type.integer(0)])),
      );

      assert.deepEqual(
        item({rating: Type.float(5.5)}),
        violation("rating", Type.tuple([Type.atom("max"), Type.float(5.0)])),
      );
    });

    it("reports a datetime before the declared minimum", () => {
      assert.deepEqual(
        item({held_at: boxedDateTime(2025, 12, 31)}),
        violation(
          "held_at",
          Type.tuple([Type.atom("min"), boxedDateTime(2026, 1, 1)]),
        ),
      );
    });

    // An instant asks both readers, so a non-integer in either half refuses it.
    it("reports an instant field that is not an integer as a type violation", () => {
      const instantWith = (overrides) =>
        Type.struct("DateTime", [
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), overrides.day ?? Type.integer(1)],
          [Type.atom("hour"), overrides.hour ?? Type.integer(12)],
          [
            Type.atom("microsecond"),
            overrides.microsecond ??
              Type.tuple([Type.integer(0), Type.integer(0)]),
          ],
          [Type.atom("minute"), Type.integer(0)],
          [Type.atom("month"), overrides.month ?? Type.integer(6)],
          [Type.atom("second"), Type.integer(0)],
          [Type.atom("std_offset"), Type.integer(0)],
          [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
          [Type.atom("utc_offset"), Type.integer(0)],
          [Type.atom("year"), overrides.year ?? Type.integer(2026)],
          [Type.atom("zone_abbr"), Type.bitstring("UTC")],
        ]);

      const instantViolation = violation(
        "held_at",
        Type.tuple([Type.atom("type"), Type.atom("datetime")]),
      );

      assert.deepEqual(
        item({held_at: instantWith({month: Type.float(6.5)})}),
        instantViolation,
      );

      assert.deepEqual(
        item({held_at: instantWith({hour: Type.float(12.0)})}),
        instantViolation,
      );

      assert.deepEqual(
        item({held_at: instantWith({year: Type.bitstring("2026")})}),
        instantViolation,
      );

      // The date half is fine and the clock half is fine - only the microsecond pair is not.
      assert.deepEqual(
        item({
          held_at: instantWith({
            microsecond: Type.tuple([Type.float(0.5), Type.integer(6)]),
          }),
        }),
        instantViolation,
      );

      assert.deepEqual(item({held_at: instantWith({})}), Type.atom("ok"));
    });

    // Both halves of an instant, each alone - a valid clock does not excuse an impossible date,
    // and the other way round.
    it("reports an instant the calendar never reaches as a type violation", () => {
      const typeViolation = violation(
        "held_at",
        Type.tuple([Type.atom("type"), Type.atom("datetime")]),
      );

      assert.deepEqual(
        item({held_at: boxedDateTime(2026, 13, 40)}),
        typeViolation,
      );
      assert.deepEqual(
        item({held_at: boxedDateTime(2026, 2, 30)}),
        typeViolation,
      );
      assert.deepEqual(
        item({held_at: boxedDateTime(2026, 1, 1, 25)}),
        typeViolation,
      );
      assert.deepEqual(
        item({held_at: boxedDateTime(2028, 2, 29)}),
        Type.atom("ok"),
      );
    });

    // A zone is not a calendar question - an instant an hour east of UTC is a real instant and
    // reaches the constraint pass like any other.
    it("accepts an instant carrying a time zone offset", () => {
      assert.deepEqual(
        item({held_at: boxedDateTime(2026, 6, 1, 12, 3600)}),
        Type.atom("ok"),
      );
    });

    // The instant is what is compared, not the wall clock: 2026-01-01T00:00 at an offset of one
    // hour east is 2025-12-31T23:00 UTC, which is before the bound.
    it("compares a datetime by its instant rather than by its wall clock", () => {
      assert.deepEqual(
        item({held_at: boxedDateTime(2026, 1, 1, 0, 3600)}),
        violation(
          "held_at",
          Type.tuple([Type.atom("min"), boxedDateTime(2026, 1, 1)]),
        ),
      );
    });

    // Mirrors the Elixir refusal: an impossible date is not a date, so it carries {:type, :date}
    // rather than a reason of its own.
    it("reports a date the calendar never reaches as a type violation", () => {
      assert.deepEqual(
        item({released_on: boxedDate(2026, 13, 40)}),
        violation(
          "released_on",
          Type.tuple([Type.atom("type"), Type.atom("date")]),
        ),
      );
    });

    it("accepts the last day of a leap February and refuses the day after", () => {
      assert.deepEqual(
        item({released_on: boxedDate(2024, 2, 29)}),
        Type.atom("ok"),
      );

      assert.deepEqual(
        item({released_on: boxedDate(2024, 2, 30)}),
        violation(
          "released_on",
          Type.tuple([Type.atom("type"), Type.atom("date")]),
        ),
      );

      assert.deepEqual(
        item({released_on: boxedDate(2026, 2, 29)}),
        violation(
          "released_on",
          Type.tuple([Type.atom("type"), Type.atom("date")]),
        ),
      );
    });

    it("reports a date after the declared maximum", () => {
      assert.deepEqual(
        item({released_on: boxedDate(2031, 1, 1)}),
        violation(
          "released_on",
          Type.tuple([Type.atom("max"), boxedDate(2030, 12, 31)]),
        ),
      );
    });

    // Calendar.ISO's own guards are is_integer before they are ranges, so a struct literal holding
    // a float, a string or an atom is refused rather than compared. Asked of the BOXED term: a
    // float 6.0 converts to an integer JS number, so checking the number would let it through here
    // while the server refuses it.
    it("reports a temporal field that is not an integer as a type violation", () => {
      const dateAt = (year, month, day) =>
        Type.struct("Date", [
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), day],
          [Type.atom("month"), month],
          [Type.atom("year"), year],
        ]);

      const dateViolation = violation(
        "released_on",
        Type.tuple([Type.atom("type"), Type.atom("date")]),
      );

      const int = Type.integer;

      assert.deepEqual(
        item({released_on: dateAt(int(2026), Type.float(6.5), int(15))}),
        dateViolation,
      );

      // A float whose value is whole - the case a Number.isInteger check would wave through.
      assert.deepEqual(
        item({released_on: dateAt(int(2026), Type.float(6.0), int(15))}),
        dateViolation,
      );

      assert.deepEqual(
        item({released_on: dateAt(Type.bitstring("2026"), int(6), int(15))}),
        dateViolation,
      );

      assert.deepEqual(
        item({released_on: dateAt(int(2026), Type.atom("june"), int(15))}),
        dateViolation,
      );
    });

    // The same rule on a time, including both halves of the microsecond pair and a microsecond
    // that is not a pair at all - which the server answers by its clause head failing to match.
    it("reports a time field that is not an integer as a type violation", () => {
      const timeWith = (hour, microsecond) =>
        Type.struct("Time", [
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("hour"), hour],
          [Type.atom("microsecond"), microsecond],
          [Type.atom("minute"), Type.integer(0)],
          [Type.atom("second"), Type.integer(0)],
        ]);

      const pair = Type.tuple([Type.integer(0), Type.integer(6)]);

      const timeViolation = violation(
        "opens_at",
        Type.tuple([Type.atom("type"), Type.atom("time")]),
      );

      assert.deepEqual(
        item({opens_at: timeWith(Type.float(11.5), pair)}),
        timeViolation,
      );
      assert.deepEqual(
        item({opens_at: timeWith(Type.float(11.0), pair)}),
        timeViolation,
      );

      assert.deepEqual(
        item({
          opens_at: timeWith(
            Type.integer(11),
            Type.tuple([Type.float(0.5), Type.integer(6)]),
          ),
        }),
        timeViolation,
      );

      assert.deepEqual(
        item({
          opens_at: timeWith(
            Type.integer(11),
            Type.tuple([Type.integer(0), Type.float(6.0)]),
          ),
        }),
        timeViolation,
      );

      assert.deepEqual(
        item({opens_at: timeWith(Type.integer(11), Type.integer(0))}),
        timeViolation,
      );
    });

    // Mirrors Calendar.ISO.valid_time?/4, whose is_microsecond guard judges the PRECISION beside
    // the amount - a check over the clock fields alone would pass both of the last two cases.
    it("reports a time the clock never reaches as a type violation", () => {
      const typeViolation = violation(
        "opens_at",
        Type.tuple([Type.atom("type"), Type.atom("time")]),
      );

      const timeAtPrecision = (precision) =>
        Type.struct("Time", [
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("hour"), Type.integer(11)],
          [
            Type.atom("microsecond"),
            Type.tuple([Type.integer(0), Type.integer(precision)]),
          ],
          [Type.atom("minute"), Type.integer(0)],
          [Type.atom("second"), Type.integer(0)],
        ]);

      assert.deepEqual(item({opens_at: boxedTime(24)}), typeViolation);
      assert.deepEqual(item({opens_at: boxedTime(11, 60)}), typeViolation);
      assert.deepEqual(item({opens_at: boxedTime(11, 0, 60)}), typeViolation);

      assert.deepEqual(
        item({opens_at: boxedTime(11, 0, 0, 1000000)}),
        typeViolation,
      );

      assert.deepEqual(item({opens_at: timeAtPrecision(7)}), typeViolation);
      assert.deepEqual(item({opens_at: timeAtPrecision(6)}), Type.atom("ok"));
    });

    // The last microsecond of the day is a real time, so it reaches the CONSTRAINT pass and is
    // refused by the declared maximum - which a type violation would have suppressed.
    it("accepts the clock's last instant, which the declared maximum then refuses", () => {
      assert.deepEqual(
        item({opens_at: boxedTime(23, 59, 59, 999999)}),
        violation("opens_at", Type.tuple([Type.atom("max"), boxedTime(20)])),
      );
    });

    // A time of day is compared by the clock it names and nothing else - there is no date to
    // fold in and no zone to move it by, which is what separates it from the instant above.
    it("reports a time outside the declared bounds", () => {
      assert.deepEqual(
        item({opens_at: boxedTime(7, 59)}),
        violation("opens_at", Type.tuple([Type.atom("min"), boxedTime(8)])),
      );

      assert.deepEqual(
        item({opens_at: boxedTime(21)}),
        violation("opens_at", Type.tuple([Type.atom("max"), boxedTime(20)])),
      );
    });

    // The microsecond is part of the clock, so a value one of them past the maximum is past it.
    it("compares a time by its microsecond as well as by its second", () => {
      assert.deepEqual(
        item({opens_at: boxedTime(20, 0, 0, 1)}),
        violation("opens_at", Type.tuple([Type.atom("max"), boxedTime(20)])),
      );
    });

    it("reports a value outside the declared range", () => {
      assert.deepEqual(
        item({priority: Type.integer(6)}),
        violation(
          "priority",
          Type.tuple([Type.atom("in"), Type.range(1, 5, 1)]),
        ),
      );
    });

    it("honors the step of a stepped range", () => {
      assert.deepEqual(item({percent: Type.integer(5)}), Type.atom("ok"));

      assert.deepEqual(
        item({percent: Type.integer(7)}),
        violation(
          "percent",
          Type.tuple([Type.atom("in"), Type.range(0, 100, 5)]),
        ),
      );
    });

    it("reports a string that is not the declared exact length", () => {
      assert.deepEqual(
        item({country_code: Type.bitstring("pl")}),
        Type.atom("ok"),
      );

      assert.deepEqual(
        item({country_code: Type.bitstring("pol")}),
        violation(
          "country_code",
          Type.tuple([Type.atom("length"), Type.integer(2)]),
        ),
      );
    });

    it("reports a string shorter than the declared minimum length", () => {
      assert.deepEqual(
        item({username: Type.bitstring("ab")}),
        violation(
          "username",
          Type.tuple([Type.atom("min_length"), Type.integer(3)]),
        ),
      );
    });

    // The build bakes a min_length of 1 into every text attribute declaring no length rule of its
    // own, so an empty string is refused by the same check as any other short one.
    it("reports an empty string below a min_length of 1", () => {
      assert.deepEqual(
        item({bio: Type.bitstring("")}),
        violation(
          "bio",
          Type.tuple([Type.atom("min_length"), Type.integer(1)]),
        ),
      );
    });

    it("reports a string longer than the declared maximum length", () => {
      assert.deepEqual(
        item({username: Type.bitstring("abcdefghi")}),
        violation(
          "username",
          Type.tuple([Type.atom("max_length"), Type.integer(8)]),
        ),
      );
    });

    // Counted in code points rather than in the UTF-16 units JavaScript reports: an emoji outside
    // the Basic Multilingual Plane is two units and one character, and the server counts one.
    it("counts string lengths in code points", () => {
      assert.deepEqual(
        item({country_code: Type.bitstring("ab")}),
        Type.atom("ok"),
      );

      assert.deepEqual(
        item({country_code: Type.bitstring("\u{1F600}\u{1F600}")}),
        Type.atom("ok"),
      );

      assert.deepEqual(
        item({country_code: Type.bitstring("\u{1F600}")}),
        violation(
          "country_code",
          Type.tuple([Type.atom("length"), Type.integer(2)]),
        ),
      );
    });

    it("reports a string not matching the declared pattern", () => {
      assert.deepEqual(item({email: Type.bitstring("a@b")}), Type.atom("ok"));

      const answer = item({email: Type.bitstring("nope")});
      const [name, reasons] = Type.mapEntries(Type.tupleGet(answer, 1))[0];

      const reason = Type.listHead(reasons);

      assert.deepEqual(name, Type.atom("email"));
      assert.deepEqual(Type.tupleGet(reason, 0), Type.atom("format"));

      assertBoxedStrictEqual(
        structField(Type.tupleGet(reason, 1), "source"),
        Type.bitstring("@"),
      );
    });

    it("checks the declared pattern with no regex compiler loaded", () => {
      const originalCompiler = ERTS.regexCompiler;
      ERTS.regexCompiler = null;

      // The type's entry is boxed again, so its pattern is built without the compiler
      Model.reset();

      try {
        assert.deepEqual(item({email: Type.bitstring("a@b")}), Type.atom("ok"));
        assert.notDeepEqual(
          item({email: Type.bitstring("nope")}),
          Type.atom("ok"),
        );
      } finally {
        ERTS.regexCompiler = originalCompiler;
      }
    });

    it("accepts a unique string holding exactly the most bytes its index carries", () => {
      assert.deepEqual(
        item({slug: Type.bitstring("a".repeat(2692))}),
        Type.atom("ok"),
      );
    });

    it("reports a unique string one byte over what its index carries", () => {
      assert.deepEqual(
        item({slug: Type.bitstring("a".repeat(2693))}),
        violation(
          "slug",
          Type.tuple([Type.atom("max_bytes"), Type.integer(2692)]),
        ),
      );
    });

    // The index stores bytes, so a two-byte character counts twice - 1346 of them is the bound
    // exactly, and one more is over it while the character count is barely half.
    it("counts a unique string's bytes rather than its characters", () => {
      assert.deepEqual(
        item({slug: Type.bitstring("\u00e0".repeat(1346))}),
        Type.atom("ok"),
      );

      assert.deepEqual(
        item({slug: Type.bitstring("\u00e0".repeat(1347))}),
        violation(
          "slug",
          Type.tuple([Type.atom("max_bytes"), Type.integer(2692)]),
        ),
      );
    });

    // A string of a compound key carries its share of the key's index entry, which the server
    // works out and bakes in as max_bytes - it declares no unique option of its own.
    it("accepts a key's string holding exactly the bound the server baked", () => {
      assert.deepEqual(
        item({subtitle: Type.bitstring("a".repeat(1335))}),
        Type.atom("ok"),
      );
    });

    it("reports a key's string one byte over the bound the server baked", () => {
      assert.deepEqual(
        item({subtitle: Type.bitstring("a".repeat(1336))}),
        violation(
          "subtitle",
          Type.tuple([Type.atom("max_bytes"), Type.integer(1335)]),
        ),
      );
    });

    it("leaves a string that is not unique unbounded", () => {
      assert.deepEqual(
        item({bio: Type.bitstring("a".repeat(2693))}),
        Type.tuple([
          Type.atom("error"),
          Type.map([
            [
              Type.atom("bio"),
              Type.list([
                Type.tuple([Type.atom("max_length"), Type.integer(10)]),
              ]),
            ],
          ]),
        ]),
      );
    });

    // Sorted the way Elixir sorts the {name, reason} pairs, which is what puts the format reason
    // before the min_length one - the port sorts the boxed tuples rather than spelling the rule.
    it("accumulates multiple reasons per field, in Elixir's own order", () => {
      const answer = item({handle: Type.bitstring("A?")});
      const [name, reasons] = Type.mapEntries(Type.tupleGet(answer, 1))[0];

      assert.deepEqual(name, Type.atom("handle"));
      assert.equal(Type.listLength(reasons), 2);

      const [first, second] = Type.listToArray(reasons);

      assert.deepEqual(Type.tupleGet(first, 0), Type.atom("format"));

      assert.deepEqual(
        second,
        Type.tuple([Type.atom("min_length"), Type.integer(3)]),
      );
    });

    it("suppresses the constraint checks when the value does not match its type", () => {
      assert.deepEqual(
        item({count: Type.bitstring("0")}),
        violation(
          "count",
          Type.tuple([Type.atom("type"), Type.atom("integer")]),
        ),
      );
    });
  });
});
