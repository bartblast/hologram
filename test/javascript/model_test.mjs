"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
  sinon,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import Erlang_Re from "../../assets/js/erlang/re.mjs";
import ERTS from "../../assets/js/erts.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import Model from "../../assets/js/model.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// The boxed forms asserted here are the ones Hologram.Compiler.Bytecode.Constant.encode/1 writes
// for the same values, which is what a template already reads when the server hands it a row - a
// client that built them any other way would answer one way for a synced row and another for a
// rendered one.
describe("Model", () => {
  let originalSync;

  const NOTIFY = "MyApp.Jobs.Notify";
  const PROJECT = "MyApp.Project";
  const TASK = "MyApp.Task";

  // Bakes the job type the way a build with no user entity type does.
  const declareAbsentActor = () => {
    const entry = globalThis.Hologram.sync.model[NOTIFY];

    delete entry.attributes.actor_id;

    entry.frameworkFields = ["actor", ...entry.frameworkFields];

    Model.reset();
  };

  // Gives the job type a relationship the framework sets, beside one of the app's own.
  const declareActorRelationship = () => {
    const entry = globalThis.Hologram.sync.model[NOTIFY];

    delete entry.attributes.actor_id;

    entry.frameworkFields = ["actor", ...entry.frameworkFields];

    entry.relationships = {
      actor: {optional: true, toMany: false, type: "MyApp.User"},
      project: {optional: true, toMany: false, type: PROJECT},
    };

    Model.reset();
  };

  // Gives the task's title only the given format.
  const declareFormat = (format) => {
    globalThis.Hologram.sync.model[TASK].constraints.title = {format};

    Model.reset();
  };

  // Tells whether the pattern of a boxed Regex struct matches the text.
  const matches = (regex, text) => {
    const result = Erlang_Re["run/3"](
      Type.bitstring(text),
      Type.mapGet(regex, Type.atom("re_pattern")),
      Type.list([Type.tuple([Type.atom("capture"), Type.atom("none")])]),
    );

    return Type.atomToString(result) === "match";
  };

  // A derived field's query over a project's tasks, as the build bakes one.
  const taskQuery = (overrides = {}) =>
    Object.assign(
      {
        cardinality: "set",
        entity: TASK,
        filter: [],
        include: {},
        skip: null,
        sort: [["id", "asc"]],
        source: {chain: ["tasks"], owner: PROJECT},
        take: null,
      },
      overrides,
    );

  // One attribute of every admitted type, a server-only one, and both relationship
  // cardinalities - the shape the build bakes for a type this client can hold.
  //
  // The to-many's target has NO entry of its own, deliberately: a build carries a type a page
  // queries or mentions, so a relationship nothing reaches through points at a name the model does
  // not hold. Boxing reads the reference field and leaves the sentinel, asking the target nothing -
  // and a box() test would fail loudly if that ever stopped being true.
  //
  // The to-one's target does have one, because boxResult() boxes the rows behind an include, and
  // a query that included a relationship would have put its type in the model by including it.
  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;

    globalThis.Hologram.sync = {
      model: {
        [PROJECT]: {
          attributes: {id: "id", name: "string"},
          constraints: {},
          defaults: {},
          // A derived field of each kind: a count, an enum, one task, and the tasks an if chooses -
          // each branch's query including another relationship.
          derived: {
            first_task: {
              definition: {query: taskQuery({cardinality: "one"})},
              entity: TASK,
              kind: "one",
            },
            lead_kind: {
              definition: {value: "MyApp.Admin"},
              kind: "scalar",
              type: "enum",
              values: ["MyApp.Admin", "MyApp.Guest"],
            },
            picked_tasks: {
              definition: {
                else: {
                  query: taskQuery({
                    include: {
                      project: {
                        cardinality: "set",
                        entity: PROJECT,
                        include: {},
                      },
                    },
                  }),
                },
                if: [["name", "==", "Website"]],
                then: {
                  query: taskQuery({
                    include: {
                      tags: {
                        cardinality: "set",
                        entity: "MyApp.Tag",
                        include: {},
                      },
                    },
                  }),
                },
              },
              entity: TASK,
              kind: "set",
            },
            task_count: {
              definition: {query: taskQuery({cardinality: "count"})},
              kind: "scalar",
              type: "integer",
              values: null,
            },
            task_ratio: {
              definition: {name: "position"},
              kind: "scalar",
              type: "float",
              values: null,
            },
            tier: {
              definition: {value: "high"},
              kind: "scalar",
              type: "enum",
              values: ["low", "high"],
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
          relationships: {},
          roles: ["editor", "owner"],
          serverOnly: [],
        },
        // A job type, whose framework attributes are the worker's to fill and no client's
        // to write.
        [NOTIFY]: {
          attributes: {
            actor_id: "id",
            actor_kind: "enum",
            created_at: "datetime",
            error: "string",
            id: "id",
            reason: "enum",
            status: "enum",
          },
          constraints: {},
          defaults: {},
          enumValues: {
            actor_kind: ["user", "visitor", "server"],
            reason: ["created"],
            status: ["queued", "running"],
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
          serverOnly: ["error"],
        },
        [TASK]: {
          attributes: {
            done: "boolean",
            due_on: "date",
            id: "id",
            internal_notes: "string",
            position: "integer",
            starts_at: "time",
            status: "enum",
            title: "string",
            updated_at: "datetime",
            weight: "float",
          },
          constraints: {
            internal_notes: {unique: true},
            position: {in: {first: 0, last: 100, step: 5}},
            title: {
              format: {
                opts: Type.list([
                  Type.atom("caseless"),
                  Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
                ]),
                parsed: [
                  0,
                  [
                    [8, 0],
                    [2, 1, null, 0, [3, 0, [[4, 97, 122], " "]]],
                    [8, 1],
                  ],
                ],
                source: "^[a-z ]+$",
              },
              max_length: 32,
              min_length: 3,
            },
            weight: {
              max: Type.float(5.0),
              min: Type.integer(0),
              optional: true,
            },
          },
          defaults: {done: Type.boolean(false), position: Type.integer(7)},
          enumValues: {status: ["open", "done"]},
          frameworkFields: [],
          relationships: {
            project: {optional: false, toMany: false, type: "MyApp.Project"},
            tags: {optional: true, toMany: true, type: "MyApp.Tag"},
          },
          serverOnly: ["internal_notes"],
        },
      },
    };

    Model.reset();
  });

  afterEach(() => {
    globalThis.Hologram.sync = originalSync;
  });

  const row = (overrides = {}) =>
    Object.assign(
      {
        done: false,
        due_on: "2026-08-16",
        id: "t1",
        position: 7,
        project_id: "p1",
        starts_at: "11:00:00.000000",
        status: "open",
        title: "Draft copy",
        updated_at: "2026-08-16T15:18:13.022508Z",
        weight: 1.5,
      },
      overrides,
    );

  const field = (boxed, name) => Type.mapGet(boxed, Type.atom(name));

  const datetime = (amount, precision) =>
    Type.map([
      [Type.atom("__struct__"), Type.alias("DateTime")],
      [Type.atom("calendar"), Type.alias("Calendar.ISO")],
      [Type.atom("day"), Type.integer(16)],
      [Type.atom("hour"), Type.integer(15)],
      [
        Type.atom("microsecond"),
        Type.tuple([Type.integer(amount), Type.integer(precision)]),
      ],
      [Type.atom("minute"), Type.integer(18)],
      [Type.atom("month"), Type.integer(8)],
      [Type.atom("second"), Type.integer(13)],
      [Type.atom("std_offset"), Type.integer(0)],
      [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
      [Type.atom("utc_offset"), Type.integer(0)],
      [Type.atom("year"), Type.integer(2026)],
      [Type.atom("zone_abbr"), Type.bitstring("UTC")],
    ]);

  const time = (amount, precision) =>
    Type.map([
      [Type.atom("__struct__"), Type.alias("Time")],
      [Type.atom("calendar"), Type.alias("Calendar.ISO")],
      [Type.atom("hour"), Type.integer(11)],
      [
        Type.atom("microsecond"),
        Type.tuple([Type.integer(amount), Type.integer(precision)]),
      ],
      [Type.atom("minute"), Type.integer(0)],
      [Type.atom("second"), Type.integer(0)],
    ]);

  describe("box()", () => {
    it("names the struct by its entity type", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(field(boxed, "__struct__"), Type.alias(TASK));
    });

    it("boxes the row's revisions into its metadata", () => {
      const boxed = Model.box(TASK, row({$revisions: {position: 3, title: 5}}));

      assert.deepEqual(
        field(boxed, "__meta__"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Entity.Metadata")],
          [Type.atom("attribute_ops"), Type.map([])],
          [Type.atom("claim"), Type.nil()],
          [Type.atom("relationship_ops"), Type.map([])],
          [
            Type.atom("revisions"),
            Type.map([
              [Type.atom("position"), Type.integer(3)],
              [Type.atom("title"), Type.integer(5)],
            ]),
          ],
          [Type.atom("stamp"), Type.nil()],
          [Type.atom("waiting"), Type.map([])],
        ]),
      );
    });

    it("boxes a row carrying no revisions with an empty metadata", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(
        field(boxed, "__meta__"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Entity.Metadata")],
          [Type.atom("attribute_ops"), Type.map([])],
          [Type.atom("claim"), Type.nil()],
          [Type.atom("relationship_ops"), Type.map([])],
          [Type.atom("revisions"), Type.map([])],
          [Type.atom("stamp"), Type.nil()],
          [Type.atom("waiting"), Type.map([])],
        ]),
      );
    });

    it("boxes a boolean, a float, an integer and a string as they are spelled", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(field(boxed, "done"), Type.boolean(false));
      assert.deepEqual(field(boxed, "position"), Type.integer(7));
      assert.deepEqual(field(boxed, "title"), Type.bitstring("Draft copy"));
      assert.deepEqual(field(boxed, "weight"), Type.float(1.5));
    });

    it("boxes a uuid as the string it is", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(field(boxed, "id"), Type.bitstring("t1"));
    });

    it("boxes a date as the struct a template reads", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(
        field(boxed, "due_on"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Date")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(16)],
          [Type.atom("month"), Type.integer(8)],
          [Type.atom("year"), Type.integer(2026)],
        ]),
      );
    });

    // The last two spellings are the ones only the SHAPE check can refuse: their fields name a
    // real day, so the calendar behind it would pass them. The wire carries one spelling per
    // date, which is what lets two equal dates be equal strings.
    it("raises for a date the wire spelled some other way", () => {
      for (const spelling of ["garbage", "2026-7-17", "2026-08-16T00:00:00Z"]) {
        assert.throw(
          () => Model.box(TASK, row({due_on: spelling})),
          HologramRuntimeError,
          `invalid date on the wire: ${spelling}`,
        );
      }
    });

    // Well-formed digits naming no day of any year, which Elixir reading the same string refuses
    // as :invalid_date - so this side refuses them too rather than building a struct saying the
    // fortieth of the thirteenth. February is the case the leap rule decides.
    it("raises for a date whose fields the calendar never reaches", () => {
      for (const spelling of ["2026-13-40", "2026-02-29", "2026-04-31"]) {
        assert.throw(
          () => Model.box(TASK, row({due_on: spelling})),
          HologramRuntimeError,
          `invalid date on the wire: ${spelling}`,
        );
      }
    });

    // The server accepts a date of any year the calendar has and spells it with Date.to_iso8601/1,
    // so a year below 0 or past 9999 arrives on the wire like any other. One year is still one
    // spelling: the server never writes fewer than four digits, a leading zero past four, a plus,
    // or a minus before year 0.
    it("boxes a date of any year the server spells, and no other spelling of one", () => {
      const yearOf = (spelling) =>
        field(
          field(Model.box(TASK, row({due_on: spelling})), "due_on"),
          "year",
        );

      assert.deepEqual(yearOf("-0001-03-01"), Type.integer(-1));
      assert.deepEqual(yearOf("-10000-03-01"), Type.integer(-10000));
      assert.deepEqual(yearOf("0000-03-01"), Type.integer(0));
      assert.deepEqual(yearOf("10000-03-01"), Type.integer(10000));
      assert.deepEqual(yearOf("20250-03-01"), Type.integer(20250));

      const others = [
        "206-03-01",
        "02025-03-01",
        "+2026-03-01",
        "-0000-03-01",
        "-00001-03-01",
      ];

      for (const spelling of others) {
        assert.throw(
          () => Model.box(TASK, row({due_on: spelling})),
          HologramRuntimeError,
          `invalid date on the wire: ${spelling}`,
        );
      }
    });

    // The calendar extended backwards keeps the leap rule as it is: years -4 and -400 are leap
    // years, and -1 and -100 are not.
    it("reads the leap rule for a year below 0", () => {
      for (const spelling of ["-0004-02-29", "-0400-02-29"]) {
        const boxed = Model.box(TASK, row({due_on: spelling}));

        assert.deepEqual(
          field(field(boxed, "due_on"), "day"),
          Type.integer(29),
        );
      }

      for (const spelling of ["-0001-02-29", "-0100-02-29"]) {
        assert.throw(
          () => Model.box(TASK, row({due_on: spelling})),
          HologramRuntimeError,
          `invalid date on the wire: ${spelling}`,
        );
      }
    });

    it("boxes the last day of a leap February", () => {
      const boxed = Model.box(TASK, row({due_on: "2024-02-29"}));

      assert.deepEqual(
        field(boxed, "due_on"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Date")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(29)],
          [Type.atom("month"), Type.integer(2)],
          [Type.atom("year"), Type.integer(2024)],
        ]),
      );
    });

    it("boxes a datetime as the struct a template reads, in UTC", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(
        field(boxed, "updated_at"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("DateTime")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(16)],
          [Type.atom("hour"), Type.integer(15)],
          [
            Type.atom("microsecond"),
            Type.tuple([Type.integer(22508), Type.integer(6)]),
          ],
          [Type.atom("minute"), Type.integer(18)],
          [Type.atom("month"), Type.integer(8)],
          [Type.atom("second"), Type.integer(13)],
          [Type.atom("std_offset"), Type.integer(0)],
          [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
          [Type.atom("utc_offset"), Type.integer(0)],
          [Type.atom("year"), Type.integer(2026)],
          [Type.atom("zone_abbr"), Type.bitstring("UTC")],
        ]),
      );
    });

    // The regex constrains digit COUNT only, so these reach the calendar rather than the shape
    // check - the date half, the clock half, and the leap rule that only February exercises.
    it("raises for a datetime whose fields the calendar never reaches", () => {
      const spellings = [
        "2026-13-40T25:00:00Z",
        "2026-02-29T00:00:00Z",
        "2026-04-31T00:00:00Z",
        "2026-08-16T24:00:00Z",
        "2026-08-16T00:60:00Z",
        "2026-08-16T00:00:60Z",
      ];

      for (const spelling of spellings) {
        assert.throw(
          () => Model.box(TASK, row({updated_at: spelling})),
          HologramRuntimeError,
          `invalid datetime on the wire: ${spelling}`,
        );
      }
    });

    it("boxes the last instant of a leap February", () => {
      const boxed = Model.box(
        TASK,
        row({updated_at: "2024-02-29T23:59:59.999999Z"}),
      );

      assert.deepEqual(
        field(field(boxed, "updated_at"), "day"),
        Type.integer(29),
      );

      assert.deepEqual(
        field(field(boxed, "updated_at"), "microsecond"),
        Type.tuple([Type.integer(999999), Type.integer(6)]),
      );
    });

    it("boxes a datetime with a year below 0 as the server spells it, and no other spelling", () => {
      const boxed = Model.box(
        TASK,
        row({updated_at: "-0001-12-31T23:30:00.000005Z"}),
      );

      assert.deepEqual(
        field(field(boxed, "updated_at"), "year"),
        Type.integer(-1),
      );

      assert.deepEqual(
        field(field(boxed, "updated_at"), "day"),
        Type.integer(31),
      );

      for (const spelling of [
        "+2026-08-16T00:00:00Z",
        "-0000-01-01T00:00:00Z",
      ]) {
        assert.throw(
          () => Model.box(TASK, row({updated_at: spelling})),
          HologramRuntimeError,
          `invalid datetime on the wire: ${spelling}`,
        );
      }
    });

    it("boxes a datetime carrying no fractional seconds", () => {
      const boxed = Model.box(TASK, row({updated_at: "2026-08-16T15:18:13Z"}));

      assert.deepEqual(
        field(field(boxed, "updated_at"), "microsecond"),
        Type.tuple([Type.integer(0), Type.integer(0)]),
      );
    });

    // The wire can spell more precision than a datetime holds, and Elixir reading the same string
    // keeps the first six digits - so this side keeps the same six, rather than a precision the
    // struct cannot carry.
    it("boxes a datetime carrying more fractional digits than microseconds", () => {
      const boxed = Model.box(
        TASK,
        row({updated_at: "2026-08-16T15:18:13.0225081Z"}),
      );

      assert.deepEqual(
        field(field(boxed, "updated_at"), "microsecond"),
        Type.tuple([Type.integer(22508), Type.integer(6)]),
      );
    });

    it("boxes an enum label as the atom it names", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(field(boxed, "status"), Type.atom("open"));
    });

    // A label beginning with an uppercase letter names a module, which is stored without the
    // prefix every module atom carries.
    it("boxes an enum label naming a module as that module", () => {
      const boxed = Model.box(TASK, row({status: "MyApp.Status.Open"}));

      assert.deepEqual(field(boxed, "status"), Type.alias("MyApp.Status.Open"));
    });

    it("boxes a time as the struct a template reads", () => {
      const boxed = Model.box(TASK, row({starts_at: "11:00:00.022508"}));

      assert.deepEqual(
        field(boxed, "starts_at"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Time")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("hour"), Type.integer(11)],
          [
            Type.atom("microsecond"),
            Type.tuple([Type.integer(22508), Type.integer(6)]),
          ],
          [Type.atom("minute"), Type.integer(0)],
          [Type.atom("second"), Type.integer(0)],
        ]),
      );
    });

    it("boxes a time carrying no fractional seconds", () => {
      const boxed = Model.box(TASK, row({starts_at: "11:00:00"}));

      assert.deepEqual(
        field(field(boxed, "starts_at"), "microsecond"),
        Type.tuple([Type.integer(0), Type.integer(0)]),
      );
    });

    it("boxes a time carrying more fractional digits than microseconds", () => {
      const boxed = Model.box(TASK, row({starts_at: "11:00:00.0225081"}));

      assert.deepEqual(
        field(field(boxed, "starts_at"), "microsecond"),
        Type.tuple([Type.integer(22508), Type.integer(6)]),
      );
    });

    it("raises for a time the wire spelled some other way", () => {
      assert.throw(
        () => Model.box(TASK, row({starts_at: "11:00"})),
        HologramRuntimeError,
        "invalid time on the wire: 11:00",
      );
    });

    // Well-formed digits naming no time of day, which Elixir reading the same string refuses as
    // :invalid_time - so this side refuses them too rather than building a struct saying 24:00.
    it("raises for a time whose clock fields are out of range", () => {
      for (const spelling of ["24:00:00", "11:60:00", "11:00:60"]) {
        assert.throw(
          () => Model.box(TASK, row({starts_at: spelling})),
          HologramRuntimeError,
          `invalid time on the wire: ${spelling}`,
        );
      }
    });

    it("boxes the last time of day the clock reaches", () => {
      const boxed = Model.box(TASK, row({starts_at: "23:59:59"}));

      assert.deepEqual(
        field(field(boxed, "starts_at"), "hour"),
        Type.integer(23),
      );
    });

    it("boxes an unset attribute as nil", () => {
      const boxed = Model.box(TASK, row({title: null}));

      assert.deepEqual(field(boxed, "title"), Type.nil());
    });

    // The value never travels and the NAME does: a read of one says which attribute is not this
    // client's to have, where nil would say it is unset.
    it("boxes an attribute the client may not have as the sentinel naming it", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(
        field(boxed, "internal_notes"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Entity.ServerOnly")],
          [
            Type.atom("__meta__"),
            Type.map([[Type.atom("field"), Type.atom("internal_notes")]]),
          ],
        ]),
      );
    });

    it("boxes a relationship nobody asked for as the sentinel naming it", () => {
      const boxed = Model.box(TASK, row());

      const notIncluded = (name) =>
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Entity.NotIncluded")],
          [
            Type.atom("__meta__"),
            Type.map([[Type.atom("field"), Type.atom(name)]]),
          ],
        ]);

      assert.deepEqual(field(boxed, "project"), notIncluded("project"));
      assert.deepEqual(field(boxed, "tags"), notIncluded("tags"));
    });

    it("boxes the reference field a to-one relationship is followed through", () => {
      const boxed = Model.box(TASK, row());

      assert.deepEqual(field(boxed, "project_id"), Type.bitstring("p1"));
    });

    it("boxes an unset reference field as nil", () => {
      const boxed = Model.box(TASK, row({project_id: null}));

      assert.deepEqual(field(boxed, "project_id"), Type.nil());
    });

    it("carries an included relationship in place of the sentinel", () => {
      const tag = Type.map([[Type.atom("id"), Type.bitstring("g1")]]);
      const tags = Type.list([tag]);

      const boxed = Model.box(TASK, row(), {tags: tags});

      assert.deepEqual(field(boxed, "tags"), tags);
    });

    it("boxes a job's actor as any to-one", () => {
      declareActorRelationship();

      const actor = Type.map([[Type.atom("id"), Type.bitstring("u1")]]);
      const boxed = Model.box(NOTIFY, {id: "n1", actor_id: "u1"}, {actor});

      assert.deepEqual(field(boxed, "actor_id"), Type.bitstring("u1"));
      assert.deepEqual(field(boxed, "actor"), actor);
    });

    // The server's struct has both fields either way.
    it("boxes a job's actor in a model with no user entity type", () => {
      declareAbsentActor();

      const boxed = Model.box(NOTIFY, {id: "n1"});

      assert.deepEqual(field(boxed, "actor_id"), Type.nil());
      assert.deepEqual(field(boxed, "actor"), Model.notIncluded("actor"));
    });
  });

  describe("absentActor()", () => {
    it("answers the actor's fields for a job with no actor relationship", () => {
      declareAbsentActor();

      assert.deepEqual(Model.absentActor(Model.entry(NOTIFY)), [
        [Type.atom("actor_id"), Type.nil()],
        [Type.atom("actor"), Model.notIncluded("actor")],
      ]);
    });

    it("answers no fields for a job with the actor relationship", () => {
      declareActorRelationship();

      assert.deepEqual(Model.absentActor(Model.entry(NOTIFY)), []);
    });

    it("answers no fields for a type that is no job", () => {
      assert.deepEqual(Model.absentActor(Model.entry(TASK)), []);
    });
  });

  describe("box() of a type declaring inverses", () => {
    const INVERSES = {
      labels: {
        forward: "projects",
        reference: false,
        sort: [],
        toMany: true,
        type: "MyApp.Label",
      },
      tasks: {
        forward: "project",
        reference: true,
        sort: [["position", "asc"]],
        toMany: true,
        type: TASK,
      },
    };

    beforeEach(() => {
      globalThis.Hologram.sync.model[PROJECT].inverses = INVERSES;

      Model.reset();
    });

    it("boxes an inverse nobody asked for as the sentinel naming it", () => {
      const boxed = Model.box(PROJECT, {id: "p1", name: "Launch"});

      assert.deepEqual(field(boxed, "tasks"), Model.notIncluded("tasks"));
      assert.deepEqual(field(boxed, "labels"), Model.notIncluded("labels"));
    });

    it("boxes an included inverse as what was included of it", () => {
      const included = Type.list([]);
      const boxed = Model.box(
        PROJECT,
        {id: "p1", name: "Launch"},
        {tasks: included},
      );

      assert.deepEqual(field(boxed, "tasks"), included);
    });

    it("leaves a derived field the row was not asked for unasked-for", () => {
      const boxed = Model.box(PROJECT, {id: "p1", name: "Launch"});

      assert.deepStrictEqual(
        field(boxed, "task_count"),
        Model.notIncluded("task_count"),
      );

      assert.deepStrictEqual(
        field(boxed, "picked_tasks"),
        Model.notIncluded("picked_tasks"),
      );
    });

    it("boxes no reference field for an inverse", () => {
      const boxed = Model.box(PROJECT, {id: "p1", name: "Launch"});

      assert.isFalse(
        Type.mapKeys(boxed).some(
          (key) => Type.atomToString(key) === "tasks_id",
        ),
      );
    });
  });

  describe("boxResult()", () => {
    const node = (overrides = {}) => ({includes: {}, row: row(overrides)});

    const term = (overrides = {}) =>
      Object.assign({cardinality: "set", entity: TASK, include: {}}, overrides);

    it("boxes a count as the number itself", () => {
      assert.deepStrictEqual(
        Model.boxResult(term({cardinality: "count"}), 7),
        Type.integer(7),
      );
    });

    it("boxes a set as a list of structs", () => {
      const boxed = Model.boxResult(term(), [node(), node({id: "t2"})]);

      assert.equal(Type.listLength(boxed), 2);
      assert.deepStrictEqual(
        field(Type.listToArray(boxed)[1], "id"),
        Type.bitstring("t2"),
      );
    });

    it("boxes a single result as one struct", () => {
      const boxed = Model.boxResult(term({cardinality: "one"}), node());

      assert.deepStrictEqual(
        field(boxed, "title"),
        Type.bitstring("Draft copy"),
      );
    });

    it("boxes a single result that matched nothing as nil", () => {
      assert.deepStrictEqual(
        Model.boxResult(term({cardinality: "one"}), null),
        Type.nil(),
      );
    });

    // The SUB-TERM says what an included node is - a node carries no type of its own - so what is
    // boxed under a relationship's name is whatever type the include named.
    it("boxes an included to-one as its own struct", () => {
      const included = node();
      included.includes = {
        project: {includes: {}, row: {id: "p1", name: "Website"}},
      };

      const boxed = Model.boxResult(
        term({
          include: {
            project: {cardinality: "one", entity: PROJECT, include: {}},
          },
        }),
        [included],
      );

      assert.deepStrictEqual(
        field(field(Type.listHead(boxed), "project"), "name"),
        Type.bitstring("Website"),
      );
    });

    it("boxes a to-one include that matched nothing as nil", () => {
      const included = node();
      included.includes = {project: null};

      const boxed = Model.boxResult(
        term({
          include: {
            project: {cardinality: "one", entity: PROJECT, include: {}},
          },
        }),
        [included],
      );

      assert.deepStrictEqual(
        field(Type.listHead(boxed), "project"),
        Type.nil(),
      );
    });

    it("boxes an included to-many as a list of structs", () => {
      const included = node();
      included.includes = {
        tags: [{includes: {}, row: {id: "p1", name: "Website"}}],
      };

      const boxed = Model.boxResult(
        term({
          include: {
            tags: {cardinality: "set", entity: PROJECT, include: {}},
          },
        }),
        [included],
      );

      assert.equal(Type.listLength(field(Type.listHead(boxed), "tags")), 1);
    });

    it("boxes an included derived value by its declared type", () => {
      const project = {
        includes: {task_count: 3, tier: "high"},
        row: {id: "p1", name: "Website"},
      };

      const boxed = Model.boxResult(
        {
          cardinality: "one",
          entity: PROJECT,
          include: {task_count: null, tier: null},
        },
        project,
      );

      assert.deepStrictEqual(field(boxed, "task_count"), Type.integer(3));
      assert.deepStrictEqual(field(boxed, "tier"), Type.atom("high"));
    });

    it("boxes a whole number a float field holds as a float, a module label as an alias, and nil", () => {
      const project = {
        includes: {lead_kind: "MyApp.Admin", task_ratio: 2, tier: null},
        row: {id: "p1", name: "Website"},
      };

      const boxed = Model.boxResult(
        {
          cardinality: "one",
          entity: PROJECT,
          include: {lead_kind: null, task_ratio: null, tier: null},
        },
        project,
      );

      assert.deepStrictEqual(
        field(boxed, "lead_kind"),
        Type.alias("MyApp.Admin"),
      );

      assert.deepStrictEqual(field(boxed, "task_ratio"), Type.float(2));
      assert.deepStrictEqual(field(boxed, "tier"), Type.nil());
    });

    it("boxes an included derived row as its own struct, or nil", () => {
      const projectTerm = {
        cardinality: "set",
        entity: PROJECT,
        include: {
          first_task: {cardinality: "set", entity: TASK, include: {}},
        },
      };

      const boxed = Model.boxResult(projectTerm, [
        {
          includes: {first_task: node()},
          row: {id: "p1", name: "Website"},
        },
        {includes: {first_task: null}, row: {id: "p2", name: "Blog"}},
      ]);

      assert.deepStrictEqual(
        field(field(Type.listHead(boxed), "first_task"), "title"),
        Type.bitstring("Draft copy"),
      );

      assert.deepStrictEqual(
        field(Type.listToArray(boxed)[1], "first_task"),
        Type.nil(),
      );
    });

    it("boxes an included derived set with what its definition includes", () => {
      const task = node();
      task.includes = {
        project: {includes: {}, row: {id: "p1", name: "Website"}},
        tags: [],
      };

      const boxed = Model.boxResult(
        {
          cardinality: "one",
          entity: PROJECT,
          include: {
            picked_tasks: {cardinality: "set", entity: TASK, include: {}},
          },
        },
        {includes: {picked_tasks: [task]}, row: {id: "p1", name: "Blog"}},
      );

      const boxedTask = Type.listHead(field(boxed, "picked_tasks"));

      assert.deepStrictEqual(
        field(field(boxedTask, "project"), "name"),
        Type.bitstring("Website"),
      );

      assert.deepStrictEqual(field(boxedTask, "tags"), Type.list([]));
    });

    it("leaves a relationship the term did not include unasked-for", () => {
      const boxed = Model.boxResult(term({cardinality: "one"}), node());

      assert.deepStrictEqual(field(boxed, "tags"), Model.notIncluded("tags"));
    });
  });

  describe("rowsTerm()", () => {
    const taskTerm = (include = {}) => ({
      cardinality: "set",
      entity: TASK,
      include,
    });

    it("embeds what every query an if may choose includes", () => {
      const term = Model.rowsTerm(PROJECT, "picked_tasks", taskTerm());

      assert.deepStrictEqual(Object.keys(term.include).sort(), [
        "project",
        "tags",
      ]);
    });

    it("keeps the definition's include of a relationship both include, gaining what the other includes", () => {
      const includedTerm = taskTerm({
        project: {
          cardinality: "set",
          entity: PROJECT,
          include: {
            first_task: {cardinality: "set", entity: TASK, include: {}},
          },
        },
      });

      const term = Model.rowsTerm(PROJECT, "picked_tasks", includedTerm);

      assert.deepStrictEqual(term.include.project, {
        cardinality: "set",
        entity: PROJECT,
        include: {
          first_task: {cardinality: "set", entity: TASK, include: {}},
        },
      });
    });

    it("returns the term a relationship is included with as it is", () => {
      const includedTerm = taskTerm();

      assert.strictEqual(
        Model.rowsTerm(TASK, "project", includedTerm),
        includedTerm,
      );
    });
  });

  describe("addIntegers()", () => {
    it("adds past what a Number holds exactly, into a BigInt", () => {
      assert.strictEqual(
        Model.addIntegers(9007199254740991, 2),
        9007199254740993n,
      );
    });

    it("answers a Number when a Number holds the sum", () => {
      assert.strictEqual(
        Model.addIntegers(9007199254740993n, -2),
        9007199254740991,
      );
    });

    it("counts a missing value as zero", () => {
      assert.strictEqual(Model.addIntegers(null, 2), 2);
    });
  });

  describe("computeSortKeys()", () => {
    it("computes a null sort key for a server-only string, whose value never arrives", () => {
      const attributes = Model.computeSortKeys(TASK, {
        id: "t1",
        title: "Łódź",
      });

      assert.isNull(attributes.internal_notes$sort);
    });

    it("computes a null sort key for an unset value", () => {
      const attributes = Model.computeSortKeys(TASK, {id: "t1", title: null});

      assert.isNull(attributes.title$sort);
    });

    it("computes a sort key for every string attribute", () => {
      const attributes = Model.computeSortKeys(TASK, {
        id: "t1",
        internal_notes: "Ödön",
        title: "Łódź",
      });

      assert.equal(attributes.internal_notes$sort, "odon");
      assert.equal(attributes.title$sort, "lodz");
    });

    it("computes no sort key for an attribute of another type", () => {
      const attributes = Model.computeSortKeys(TASK, {done: false, id: "t1"});

      assert.isUndefined(attributes.done$sort);
      assert.isUndefined(attributes.id$sort);
    });

    it("computes the sort key of a string attribute", () => {
      const attributes = Model.computeSortKeys(TASK, {
        id: "t1",
        title: "Łódź",
      });

      assert.equal(attributes.title$sort, "lodz");
    });

    it("keeps the value of a declared attribute named like another attribute's sort key", () => {
      globalThis.Hologram.sync.model["MyApp.Book"] = {
        attributes: {id: "id", title: "string", title_sort: "string"},
        relationships: {},
        serverOnly: [],
      };

      const attributes = Model.computeSortKeys("MyApp.Book", {
        id: "b1",
        title: "Zebra",
        title_sort: "1",
      });

      assert.equal(attributes.title_sort, "1");
      assert.equal(attributes.title$sort, "zebra");
    });

    // Both callers file the object they passed in, so handing back a copy would file a row with
    // no keys on it.
    it("writes into the object it was given and returns it", () => {
      const attributes = {id: "t1", title: "Łódź"};

      assert.strictEqual(Model.computeSortKeys(TASK, attributes), attributes);
      assert.equal(attributes.title$sort, "lodz");
    });
  });

  describe("unbox()", () => {
    it("unboxes a string and a uuid as the text they hold", () => {
      assert.equal(
        Model.unbox(Type.bitstring("Draft copy"), "string"),
        "Draft copy",
      );
      assert.equal(Model.unbox(Type.bitstring("t1"), "uuid"), "t1");
    });

    it("unboxes a string holding a lone surrogate the way the server stores it", () => {
      assert.equal(
        Model.unbox(Type.bitstring("a\uD800b"), "string"),
        "a\uFFFDb",
      );
    });

    it("keeps a whole surrogate pair in a string", () => {
      assert.equal(
        Model.unbox(Type.bitstring("a\u{1F600}b"), "string"),
        "a\u{1F600}b",
      );
    });

    it("unboxes a binary that isn't text without throwing", () => {
      assert.isFalse(Model.unbox(Bitstring.fromBytes([255]), "string"));
    });

    it("unboxes a boolean, an integer and a float as plain values", () => {
      assert.isFalse(Model.unbox(Type.boolean(false), "boolean"));
      assert.equal(Model.unbox(Type.integer(7), "integer"), 7);
      assert.equal(Model.unbox(Type.float(1.5), "float"), 1.5);
    });

    it("unboxes an integer a Number can't hold exactly as a BigInt", () => {
      assert.strictEqual(
        Model.unbox(Type.integer(9007199254740992n), "integer"),
        9007199254740992n,
      );

      assert.strictEqual(
        Model.unbox(Type.integer(-9007199254740993n), "integer"),
        -9007199254740993n,
      );
    });

    it("unboxes an integer a Number holds exactly as a Number", () => {
      assert.strictEqual(
        Model.unbox(Type.integer(9007199254740991n), "integer"),
        9007199254740991,
      );

      assert.strictEqual(
        Model.unbox(Type.integer(-9007199254740991n), "integer"),
        -9007199254740991,
      );
    });

    // A struct edited in an action holds whatever was put there until it's validated, and a
    // permission check reads it before that.
    it("doesn't raise on a term that isn't an integer in an integer field", () => {
      assert.strictEqual(Model.unbox(Type.float(1.5), "integer"), 1.5);
      assert.isNaN(Model.unbox(Type.atom("x"), "integer"));
    });

    it("unboxes an integer a float field takes as a Number", () => {
      assert.strictEqual(
        Model.unbox(Type.integer(9007199254740993n), "float"),
        9007199254740992,
      );
    });

    it("unboxes nil as nothing", () => {
      assert.isNull(Model.unbox(Type.nil(), "string"));
    });

    it("unboxes a date the way the wire spells one", () => {
      const date = Type.map([
        [Type.atom("__struct__"), Type.alias("Date")],
        [Type.atom("calendar"), Type.alias("Calendar.ISO")],
        [Type.atom("day"), Type.integer(6)],
        [Type.atom("month"), Type.integer(8)],
        [Type.atom("year"), Type.integer(2026)],
      ]);

      assert.equal(Model.unbox(date, "date"), "2026-08-06");
    });

    // Date.to_iso8601/1 pads the year to four digits and puts a minus before a year below 0, so one
    // day is one spelling on both tiers.
    it("unboxes a date of any year the way the server spells it", () => {
      const dateOf = (year) =>
        Type.map([
          [Type.atom("__struct__"), Type.alias("Date")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(1)],
          [Type.atom("month"), Type.integer(3)],
          [Type.atom("year"), Type.integer(year)],
        ]);

      assert.equal(Model.unbox(dateOf(-1), "date"), "-0001-03-01");
      assert.equal(Model.unbox(dateOf(-10000), "date"), "-10000-03-01");
      assert.equal(Model.unbox(dateOf(0), "date"), "0000-03-01");
      assert.equal(Model.unbox(dateOf(20250), "date"), "20250-03-01");
    });

    // The server spells a datetime as the UTC instant it stands for, whatever its zone (the
    // expected spellings are Hologram.DB.Codec.encode_json/2's for the same structs), so a query
    // value and a write mean the instant the server means.
    describe("a datetime outside UTC", () => {
      const zoned = ({
        amount = 0,
        day,
        hour,
        minute = 0,
        month,
        stdOffset = 0,
        utcOffset,
        year,
      }) =>
        Type.map([
          [Type.atom("__struct__"), Type.alias("DateTime")],
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(day)],
          [Type.atom("hour"), Type.integer(hour)],
          [
            Type.atom("microsecond"),
            Type.tuple([Type.integer(amount), Type.integer(6)]),
          ],
          [Type.atom("minute"), Type.integer(minute)],
          [Type.atom("month"), Type.integer(month)],
          [Type.atom("second"), Type.integer(0)],
          [Type.atom("std_offset"), Type.integer(stdOffset)],
          [Type.atom("time_zone"), Type.bitstring("Europe/Warsaw")],
          [Type.atom("utc_offset"), Type.integer(utcOffset)],
          [Type.atom("year"), Type.integer(year)],
          [Type.atom("zone_abbr"), Type.bitstring("CET")],
        ]);

      it("unboxes it as the instant it stands for, across a month end", () => {
        const midnight = zoned({
          day: 1,
          hour: 0,
          month: 3,
          utcOffset: 3600,
          year: 2026,
        });

        assert.equal(
          Model.unbox(midnight, "datetime"),
          "2026-02-28T23:00:00.000000Z",
        );
      });

      it("unboxes it across a leap day", () => {
        const value = zoned({
          day: 1,
          hour: 0,
          minute: 30,
          month: 3,
          utcOffset: 3600,
          year: 2024,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "2024-02-29T23:30:00.000000Z",
        );
      });

      it("unboxes it across a year end, keeping its microseconds", () => {
        const value = zoned({
          amount: 22508,
          day: 1,
          hour: 0,
          month: 1,
          utcOffset: 3600,
          year: 2026,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "2025-12-31T23:00:00.022508Z",
        );
      });

      it("unboxes it forward into the next day for an offset behind UTC", () => {
        const value = zoned({
          day: 31,
          hour: 23,
          month: 12,
          utcOffset: -18000,
          year: 2026,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "2027-01-01T04:00:00.000000Z",
        );
      });

      it("unboxes it moved by its daylight saving offset too", () => {
        const value = zoned({
          day: 1,
          hour: 1,
          month: 7,
          stdOffset: 3600,
          utcOffset: 3600,
          year: 2026,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "2026-06-30T23:00:00.000000Z",
        );
      });

      it("unboxes it moved by an offset that is not a whole number of hours", () => {
        const value = zoned({
          day: 1,
          hour: 0,
          minute: 15,
          month: 3,
          utcOffset: 20700,
          year: 2026,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "2026-02-28T18:30:00.000000Z",
        );
      });

      // Date.UTC would read year 50 as 1950.
      it("unboxes it in a year below 100", () => {
        const value = zoned({
          day: 1,
          hour: 0,
          month: 1,
          utcOffset: 3600,
          year: 50,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "0049-12-31T23:00:00.000000Z",
        );
      });

      it("unboxes it back across year 0, spelling the year below it with a minus", () => {
        const value = zoned({
          amount: 5,
          day: 1,
          hour: 0,
          minute: 30,
          month: 1,
          utcOffset: 3600,
          year: 0,
        });

        assert.equal(
          Model.unbox(value, "datetime"),
          "-0001-12-31T23:30:00.000005Z",
        );
      });
    });

    // One spelling per instant is what lets a datetime equal another as a plain string, and order
    // by its characters within a year, so a value written at any precision leaves here with six
    // fractional digits.
    it("unboxes a datetime at the precision the wire carries", () => {
      assert.equal(
        Model.unbox(datetime(22508, 6), "datetime"),
        "2026-08-16T15:18:13.022508Z",
      );
      assert.equal(
        Model.unbox(datetime(0, 0), "datetime"),
        "2026-08-16T15:18:13.000000Z",
      );
      assert.equal(
        Model.unbox(datetime(500000, 1), "datetime"),
        "2026-08-16T15:18:13.500000Z",
      );
      assert.equal(
        Model.unbox(datetime(42000, 3), "datetime"),
        "2026-08-16T15:18:13.042000Z",
      );
    });

    it("unboxes an enum label as the atom names it", () => {
      assert.equal(Model.unbox(Type.atom("open"), "enum"), "open");
    });

    it("unboxes an enum naming a module without the prefix it carries", () => {
      assert.equal(
        Model.unbox(Type.alias("MyApp.Status.Open"), "enum"),
        "MyApp.Status.Open",
      );
    });

    // One spelling per time of day, the same rule a datetime follows and for the same reason -
    // and a time read back from a column is always six digits, so a value written at fewer would
    // not equal the one the server holds.
    it("unboxes a time at the precision the wire carries", () => {
      assert.equal(Model.unbox(time(22508, 6), "time"), "11:00:00.022508");
      assert.equal(Model.unbox(time(0, 0), "time"), "11:00:00.000000");
      assert.equal(Model.unbox(time(500000, 1), "time"), "11:00:00.500000");
      assert.equal(Model.unbox(time(5000, 3), "time"), "11:00:00.005000");
    });

    // What leaves here goes back through boxing when a result is read, so the pair has to be a
    // round trip - a value that changed shape on the way out would compare against rows fine and
    // render as something else.
    it("round-trips every admitted type through boxing", () => {
      const row = {
        done: false,
        due_on: "2026-08-16",
        id: "t1",
        position: 7,
        status: "open",
        title: "Draft copy",
        updated_at: "2026-08-16T15:18:13.022508Z",
        weight: 1.5,
      };

      const boxed = Model.box(TASK, row);

      for (const [name, attributeType] of Object.entries(
        Model.entry(TASK).attributes,
      )) {
        if (name in row) {
          assert.deepEqual(
            Model.unbox(field(boxed, name), attributeType),
            row[name],
            `round trip failed for ${name}`,
          );
        }
      }
    });
  });

  describe("unboxRow()", () => {
    it("leaves a server-only attribute out rather than unboxing its sentinel", () => {
      const unboxed = Model.unboxRow(TASK, Model.box(TASK, row()));

      assert.notProperty(unboxed, "internal_notes");
    });

    it("spells a settable field holding nothing as null", () => {
      const unboxed = Model.unboxRow(TASK, Model.box(TASK, row({title: null})));

      assert.isNull(unboxed.title);
    });

    it("spells a struct's settable fields the way the wire does", () => {
      const unboxed = Model.unboxRow(TASK, Model.box(TASK, row()));

      assert.deepStrictEqual(unboxed, {
        done: false,
        due_on: "2026-08-16",
        position: 7,
        project_id: "p1",
        starts_at: "11:00:00.000000",
        status: "open",
        title: "Draft copy",
        weight: 1.5,
      });
    });
  });

  describe("describeInverse()", () => {
    beforeEach(() => {
      globalThis.Hologram.sync.model[PROJECT].inverses = {
        labels: {
          forward: "projects",
          reference: false,
          sort: [],
          toMany: true,
          type: "MyApp.Label",
        },
        tasks: {
          forward: "project",
          reference: true,
          sort: [],
          toMany: true,
          type: TASK,
        },
      };

      Model.reset();
    });

    it("names the reference column an inverse of a to-one reads", () => {
      assert.equal(
        Model.describeInverse(PROJECT, "tasks"),
        "the project_id reference of MyApp.Task",
      );
    });

    it("names the to-many relationship an inverse of one reads", () => {
      assert.equal(
        Model.describeInverse(PROJECT, "labels"),
        "the projects relationship of MyApp.Label",
      );
    });
  });

  describe("emptyMetadata()", () => {
    // Equal to what a row carrying no revisions is boxed with, which is the point: one list of
    // fields answers for a struct that was read and for one built from nothing.
    it("builds the metadata a struct that arrived from nowhere carries", () => {
      assert.deepEqual(
        Model.emptyMetadata(),
        field(Model.box(TASK, row()), "__meta__"),
      );
    });

    // Hologram.Entity.Metadata declares six fields, and a struct short of one answers a read of
    // it with a KeyError where the server's struct answers nil.
    it("carries every field the entity metadata struct declares", () => {
      const metadata = Model.emptyMetadata();

      assert.deepEqual(
        Type.mapKeys(metadata).map(Type.atomToString).toSorted(),
        [
          "__struct__",
          "attribute_ops",
          "claim",
          "relationship_ops",
          "revisions",
          "stamp",
          "waiting",
        ],
      );
    });
  });

  describe("entry()", () => {
    it("returns the type's attributes and relationships", () => {
      const entry = Model.entry(TASK);

      assert.equal(entry.attributes.title, "string");
      assert.deepEqual(entry.relationships.tags, {
        optional: true,
        toMany: true,
        type: "MyApp.Tag",
      });
    });

    // In the order the declaration spells them rather than sorted: that order is what an enum
    // attribute is ordered by, so the list is the answer rather than a set of labels.
    it("returns the declared values of an enum attribute", () => {
      const entry = Model.entry(TASK);

      assert.deepEqual(entry.enumValues, {status: ["open", "done"]});
    });

    it("returns the names the client may not have as a set", () => {
      const entry = Model.entry(TASK);

      assert.isTrue(entry.serverOnly.has("internal_notes"));
      assert.isFalse(entry.serverOnly.has("title"));
    });

    // Boxed rather than spelled the way the wire spells values: a default is applied to a struct
    // field, and a struct field holds what the declaration wrote.
    it("returns the declared defaults as the boxed terms they were baked as", () => {
      const entry = Model.entry(TASK);

      assert.deepEqual(entry.defaults, {
        done: Type.boolean(false),
        position: Type.integer(7),
      });
    });

    it("returns the framework-owned attribute names", () => {
      assert.deepEqual(Model.entry(TASK).frameworkFields, []);
    });

    it("returns whether a relationship is optional", () => {
      const entry = Model.entry(TASK);

      assert.isFalse(entry.relationships.project.optional);
      assert.isTrue(entry.relationships.tags.optional);
    });

    it("builds a declared range as the struct a membership test walks", () => {
      assert.deepEqual(
        Model.entry(TASK).constraints.position.in,
        Type.range(0, 100, 5),
      );
    });

    // Compiled here because a pattern exists only inside the runtime that compiled it. The
    // options travel with the parsed form, so a caseless pattern stays caseless - and they travel as
    // the TERM they are, because not every one of them is a name: ~r/x/s reads back as
    // [:dotall, {:newline, :anycrlf}], which is the shape the second option here stands for.
    it("compiles a declared format into the regex struct a violation carries", () => {
      const format = Model.entry(TASK).constraints.title.format;

      assert.deepEqual(field(format, "__struct__"), Type.alias("Regex"));
      assertBoxedStrictEqual(
        field(format, "source"),
        Type.bitstring("^[a-z ]+$"),
      );

      assertBoxedStrictEqual(
        field(format, "opts"),
        Type.list([
          Type.atom("caseless"),
          Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
        ]),
      );

      assert.isTrue(matches(format, "ABC"));
    });

    it("compiles a declared format once, when it's first read", () => {
      const compileSpy = sinon.spy(ERTS.regex, "entryFromParsed");

      try {
        const constraints = Model.entry(TASK).constraints.title;

        assert.isTrue("format" in constraints);
        assert.isTrue(Object.hasOwn(constraints, "format"));
        assert.include(Object.keys(constraints), "format");

        sinon.assert.notCalled(compileSpy);

        assert.strictEqual(constraints.format, constraints.format);

        sinon.assert.calledOnce(compileSpy);
      } finally {
        compileSpy.restore();
      }
    });

    it("compiles a declared format with no regex compiler loaded", () => {
      const originalCompiler = ERTS.regexCompiler;
      ERTS.regexCompiler = null;

      try {
        assert.isTrue(
          matches(Model.entry(TASK).constraints.title.format, "ABC"),
        );
      } finally {
        ERTS.regexCompiler = originalCompiler;
      }
    });

    it("compiles a declared format with the E modifier", () => {
      declareFormat({
        opts: Type.list([Type.atom("export")]),
        parsed: "x",
        source: "x",
      });

      const format = Model.entry(TASK).constraints.title.format;

      assertBoxedStrictEqual(
        field(format, "opts"),
        Type.list([Type.atom("export")]),
      );

      assert.isTrue(matches(format, "axb"));
      assert.isFalse(matches(format, "ab"));
    });

    // The build leaves out the parsed form of a regex its parser doesn't handle.
    it("raises when a declared format without its parsed form is read", () => {
      declareFormat({opts: Type.list([]), source: "a(?C1)b"});

      const constraints = Model.entry(TASK).constraints.title;

      assert.throw(
        () => constraints.format,
        HologramRuntimeError,
        "the client doesn't support the regex of a declared format: a(?C1)b",
      );
    });

    it("keeps bounds, lengths and flags as the build baked them", () => {
      const constraints = Model.entry(TASK).constraints;

      assert.deepEqual(constraints.weight.max, Type.float(5.0));
      assert.deepEqual(constraints.weight.min, Type.integer(0));
      assert.isTrue(constraints.weight.optional);
      assert.equal(constraints.title.max_length, 32);
      assert.equal(constraints.title.min_length, 3);
      assert.isTrue(constraints.internal_notes.unique);
    });

    it("returns nothing for an attribute declaring no constraint", () => {
      assert.isUndefined(Model.entry(TASK).constraints.done);
    });

    // A row of a type this build never told the client about is a row it cannot read - which is
    // what a bundle older than the server looks like from here.
    it("raises for a type this build does not carry", () => {
      assert.throw(
        () => Model.entry("MyApp.Unknown"),
        HologramRuntimeError,
        "entity type MyApp.Unknown is not part of this build's data model",
      );
    });
  });

  describe("foreignInverses()", () => {
    const POST = "MyApp.Post";
    const TAG = "MyApp.Tag";

    beforeEach(() => {
      const inverse = (forward, reference = false) => ({
        forward,
        reference,
        sort: [],
        toMany: true,
        type: POST,
      });

      globalThis.Hologram.sync.model[TAG] = {
        attributes: {id: "id"},
        inverses: {
          authored: inverse("author", true),
          drafts: inverse("draft_tags"),
          posts: inverse("tags"),
        },
        relationships: {},
        serverOnly: [],
      };

      Model.reset();
    });

    it("returns the names that reverse another relationship or another type here", () => {
      assert.deepStrictEqual(
        Model.foreignInverses({
          [TAG]: {
            authored: [POST, "co_author_tags"],
            drafts: [TASK, "draft_tags"],
            posts: [POST, "draft_tags"],
          },
        }),
        new Map([[TAG, new Set(["authored", "drafts", "posts"])]]),
      );
    });

    it("leaves out a name that reverses the same here", () => {
      assert.deepStrictEqual(
        Model.foreignInverses({
          [TAG]: {drafts: [POST, "tags"], posts: [POST, "tags"]},
        }),
        new Map([[TAG, new Set(["drafts"])]]),
      );

      assert.deepStrictEqual(
        Model.foreignInverses({[TAG]: {posts: [POST, "tags"]}}),
        new Map(),
      );
    });

    it("leaves out a name and a type the model doesn't have", () => {
      assert.deepStrictEqual(
        Model.foreignInverses({
          "MyApp.Stray": {posts: [POST, "tags"]},
          [TAG]: {articles: [POST, "tags"], constructor: [POST, "tags"]},
        }),
        new Map(),
      );
    });

    it("returns none when nothing is said", () => {
      assert.deepStrictEqual(Model.foreignInverses(undefined), new Map());
    });
  });

  describe("isForeignInverse()", () => {
    const TAG = "MyApp.Tag";

    beforeEach(() => {
      globalThis.Hologram.sync.model[TAG] = {
        attributes: {id: "id"},
        inverses: {
          tasks: {
            forward: "tags",
            reference: false,
            sort: [],
            toMany: true,
            type: TASK,
          },
        },
        relationships: {},
        serverOnly: [],
      };

      Model.reset();
    });

    it("tells whether the name reverses another relationship or another type here", () => {
      assert.isTrue(Model.isForeignInverse(TAG, "tasks", [TASK, "labels"]));
      assert.isTrue(
        Model.isForeignInverse(TAG, "tasks", ["MyApp.Post", "tags"]),
      );
      assert.isFalse(Model.isForeignInverse(TAG, "tasks", [TASK, "tags"]));
    });

    it("is false for a name and a type the model doesn't have", () => {
      assert.isFalse(Model.isForeignInverse(TAG, "posts", [TASK, "labels"]));

      assert.isFalse(
        Model.isForeignInverse("MyApp.Stray", "tasks", [TASK, "labels"]),
      );
    });
  });

  describe("inverses()", () => {
    it("returns no inverses for an entry baked without any", () => {
      assert.deepEqual(Model.inverses(TASK), {});
    });
  });

  describe("inversesReversing()", () => {
    const POST = "MyApp.Post";
    const TAG = "MyApp.Tag";

    const inverse = (overrides = {}) => ({
      forward: "tags",
      reference: false,
      sort: [],
      toMany: true,
      type: POST,
      ...overrides,
    });

    const declare = (inverses) => {
      globalThis.Hologram.sync.model[POST] = {
        attributes: {id: "id"},
        relationships: {
          author: {toMany: false, type: TAG},
          strays: {toMany: true, type: "MyApp.Stray"},
          tags: {toMany: true, type: TAG},
        },
        serverOnly: [],
      };

      globalThis.Hologram.sync.model[TAG] = {
        attributes: {id: "id"},
        inverses,
        relationships: {},
        serverOnly: [],
      };

      Model.reset();
    };

    it("returns the target type's inverses that reverse the to-many, and no other", () => {
      declare({
        authored: inverse({forward: "author", reference: true}),
        others: inverse({forward: "others"}),
        posts: inverse(),
        strangers: inverse({type: TASK}),
      });

      assert.deepStrictEqual(Model.inversesReversing(POST, "tags"), [
        {name: "posts", type: TAG},
      ]);
    });

    it("returns none for a to-one, an unknown name or a type outside the model", () => {
      declare({posts: inverse()});

      assert.deepStrictEqual(Model.inversesReversing(POST, "author"), []);
      assert.deepStrictEqual(Model.inversesReversing(POST, "constructor"), []);
      assert.deepStrictEqual(Model.inversesReversing(POST, "strays"), []);
      assert.deepStrictEqual(
        Model.inversesReversing("MyApp.Stray", "tags"),
        [],
      );
    });

    it("follows a changed model once it's reset", () => {
      declare({posts: inverse()});
      Model.inversesReversing(POST, "tags");

      declare({articles: inverse()});

      assert.deepStrictEqual(Model.inversesReversing(POST, "tags"), [
        {name: "articles", type: TAG},
      ]);
    });
  });

  describe("jobActor()", () => {
    const USER_ID = "0aGJ5mNcXSwoOBqfO8DkYM";

    it("answers the given user", () => {
      declareActorRelationship();

      assert.deepStrictEqual(Model.jobActor(NOTIFY, USER_ID), {
        actor_id: USER_ID,
        actor_kind: "user",
      });
    });

    it("answers a visitor for no user", () => {
      declareActorRelationship();

      assert.deepStrictEqual(Model.jobActor(NOTIFY, null), {
        actor_id: null,
        actor_kind: "visitor",
      });
    });

    it("answers a visitor when the app has no user entity type", () => {
      declareAbsentActor();

      assert.deepStrictEqual(Model.jobActor(NOTIFY, USER_ID), {
        actor_id: null,
        actor_kind: "visitor",
      });
    });

    it("answers nothing for a type that isn't a job", () => {
      assert.deepStrictEqual(Model.jobActor(TASK, USER_ID), {});
    });
  });

  describe("notIncluded()", () => {
    // Equal to what boxing leaves in place of a relationship nobody asked for - the same sentinel
    // from both directions, so a struct built here reads like one built from a row.
    it("builds the sentinel naming the field nobody asked for", () => {
      assert.deepEqual(
        Model.notIncluded("tags"),
        field(Model.box(TASK, row()), "tags"),
      );
    });
  });

  describe("serverOnly()", () => {
    it("builds the sentinel naming the attribute", () => {
      assert.deepEqual(
        Model.serverOnly("token"),
        Type.map([
          [Type.atom("__struct__"), Type.alias("Hologram.Entity.ServerOnly")],
          [
            Type.atom("__meta__"),
            Type.map([[Type.atom("field"), Type.atom("token")]]),
          ],
        ]),
      );
    });
  });

  // The order asserted is Date.compare/2's and DateTime.compare/2's over the same values.
  describe("compareTemporal()", () => {
    // Within one year the month and day decide, below 0 and past 9999 as anywhere else, and a year
    // of four digits against a wider one is a comparison of years rather than characters.
    it("orders dates by their years as numbers, then by month and day", () => {
      const ordered = [
        "-10000-01-01",
        "-0002-12-31",
        "-0001-02-01",
        "-0001-11-30",
        "0000-01-01",
        "2026-03-01",
        "9999-12-31",
        "10000-01-01",
        "10000-12-31",
        "20250-01-01",
      ];

      for (const [index, left] of ordered.entries()) {
        for (const [otherIndex, right] of ordered.entries()) {
          assert.equal(
            Model.compareTemporal(left, right),
            Math.sign(index - otherIndex),
            `${left} against ${right}`,
          );
        }
      }
    });

    // The wall clock's own spelling (toISOString) of a year past 9999 carries a plus and two more
    // digits - one year, however it is spelled, compares as that year.
    it("orders a year by its number, however wide or signed its spelling", () => {
      assert.equal(
        Model.compareTemporal(
          "+010000-01-01T00:00:00.000000Z",
          "9999-12-31T23:59:59.999999Z",
        ),
        1,
      );

      assert.equal(Model.compareTemporal("-000001-01-01", "-0001-01-01"), 0);
      assert.equal(Model.compareTemporal("-0001-01-01", "-000001-01-01"), 0);
    });

    it("orders datetimes by their years, then by the instant within one", () => {
      assert.equal(
        Model.compareTemporal(
          "-0002-12-31T23:59:59.999999Z",
          "-0001-01-01T00:00:00.000000Z",
        ),
        -1,
      );

      assert.equal(
        Model.compareTemporal(
          "2026-03-01T10:00:00.000001Z",
          "2026-03-01T10:00:00.000000Z",
        ),
        1,
      );

      assert.equal(
        Model.compareTemporal(
          "0000-01-01T00:00:00.000000Z",
          "0000-01-01T00:00:00.000000Z",
        ),
        0,
      );
    });
  });

  describe("wireDateTime()", () => {
    it("spells an instant the way a datetime arrives on the wire", () => {
      const microseconds = Date.UTC(2026, 7, 29, 14, 32, 7, 481) * 1000 + 7;

      assert.equal(
        Model.wireDateTime(microseconds),
        "2026-08-29T14:32:07.481007Z",
      );
    });

    it("spells a whole second with its fraction, so every value has the same shape", () => {
      const microseconds = Date.UTC(2026, 7, 29, 14, 32, 7) * 1000;

      assert.equal(
        Model.wireDateTime(microseconds),
        "2026-08-29T14:32:07.000000Z",
      );
    });
  });

  describe("widenedTo()", () => {
    it("reads an integer of 2^64 or more the way the BEAM converts it to a float", () => {
      const integer = (1n << 120n) + (1n << 67n) + 1n;

      assert.equal(Model.widenedTo(integer, "float"), 1.3292279957849162e36);
    });
  });

  describe("settableFields()", () => {
    it("answers the declared attributes and a to-one's reference field, sorted", () => {
      assert.deepStrictEqual(Model.settableFields(TASK), [
        "done",
        "due_on",
        "position",
        "project_id",
        "starts_at",
        "status",
        "title",
        "weight",
      ]);
    });

    it("leaves out the attributes a job's framework fills", () => {
      assert.deepStrictEqual(Model.settableFields(NOTIFY), ["reason"]);
    });

    it("leaves out the reference of a relationship a job's framework fills", () => {
      declareActorRelationship();

      assert.deepStrictEqual(Model.settableFields(NOTIFY), [
        "project_id",
        "reason",
      ]);
    });
  });

  describe("sortKeyField()", () => {
    it("names the field a string attribute's sort key is filed under", () => {
      assert.equal(Model.sortKeyField("title"), "title$sort");
    });
  });

  describe("readIntegers()", () => {
    const TYPE = "MyApp.Counted";

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TYPE]: {
            attributes: {id: "id", label: "string", n: "integer"},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    it("reads an integer attribute's text as a BigInt", () => {
      assert.strictEqual(
        Model.readIntegers(TYPE, {n: "-9007199254740993"}).n,
        -9007199254740993n,
      );
    });

    it("leaves a Number, a BigInt and null as they are", () => {
      assert.strictEqual(Model.readIntegers(TYPE, {n: 42}).n, 42);
      assert.strictEqual(Model.readIntegers(TYPE, {n: 5n}).n, 5n);
      assert.isNull(Model.readIntegers(TYPE, {n: null}).n);
    });

    it("leaves another attribute's text as it is", () => {
      assert.strictEqual(Model.readIntegers(TYPE, {label: "12"}).label, "12");
    });
  });

  describe("integer literals in the rules", () => {
    const TYPE = "MyApp.Counted";

    const literal = {$integer: "9007199254740993"};

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TYPE]: {
            attributes: {id: "id", n: "integer"},
            derived: {
              cap: {
                definition: {value: literal},
                kind: "scalar",
                type: "integer",
              },
            },
            policy: {
              read: [
                {predicates: [["n", "in", [1, literal]]], to: null, via: null},
              ],
            },
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    it("reads a derived field's literal as a BigInt", () => {
      assert.strictEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Model.derivedField(TYPE, "cap").definition.value,
        9007199254740993n,
      );
    });

    it("reads a rule's literal as a BigInt, wherever it sits", () => {
      assert.deepEqual(Model.entry(TYPE).policy.read[0].predicates, [
        ["n", "in", [1, 9007199254740993n]],
      ]);
    });

    it("leaves the model holding JSON, for another tab to take", () => {
      Model.entry(TYPE);

      assert.doesNotThrow(() => JSON.stringify(Model.serializedEntries()));
      assert.deepEqual(
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        Model.serializedEntries()[TYPE].derived.cap.definition.value,
        literal,
      );
    });

    it("reads one policy into one object, however often it is asked for", () => {
      const policy = globalThis.Hologram.sync.model[TYPE].policy;

      assert.strictEqual(Model.readPolicy(policy), Model.readPolicy(policy));
    });

    it("hands back rules holding no literal as they are", () => {
      const policy = {read: [{predicates: [], to: null, via: null}]};

      globalThis.Hologram.sync.model[TYPE].policy = policy;
      Model.reset();

      assert.strictEqual(Model.entry(TYPE).policy, policy);
    });
  });

  describe("checkedInverse()", () => {
    const DOC = "MyApp.Doc";

    const notes = {
      forward: "docs",
      reference: false,
      sort: [],
      toMany: true,
      type: TASK,
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {model: {[DOC]: {inverses: {notes}}}};
      Model.reset();
    });

    it("answers the tab's own inverse when no rules redefined it", () => {
      assert.deepStrictEqual(Model.checkedInverse(DOC, "notes"), notes);
    });

    it("answers undefined for a name the type has no inverse by", () => {
      assert.isUndefined(Model.checkedInverse(DOC, "toString"));
    });
  });

  describe("replaceRules()", () => {
    const DOC = "MyApp.Doc";
    const FOLDER = "MyApp.Folder";

    const readRule = (predicates) => ({predicates, to: null, via: null});

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [DOC]: {
            attributes: {archived: "boolean", id: "id", public: "boolean"},
            derived: {
              kept: {definition: {value: "k"}, kind: "scalar", type: "string"},
              label: {definition: {value: "a"}, kind: "scalar", type: "string"},
            },
            inverses: {
              kept_notes: {
                forward: "doc",
                reference: true,
                sort: [],
                toMany: true,
                type: TASK,
              },
            },
            operations: ["archive"],
            policy: {read: [readRule([["public", "==", true]])]},
            relationships: {},
          },
          [TASK]: {
            attributes: {id: "id"},
            derived: {},
            inverses: {},
            operations: [],
            policy: {read: [readRule([])]},
            relationships: {},
          },
        },
        policyDigest: "aaaa",
      };

      Model.reset();
    });

    it("remembers the update names the new rules no longer carry", () => {
      globalThis.Hologram.sync.model[DOC].updateNames = ["approve", "archive"];

      Model.replaceRules({
        [DOC]: {
          derived: {},
          inverses: {},
          operations: ["approve"],
          policy: {},
          updateNames: ["approve"],
          verdicts: {},
        },
      });

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].formerUpdateNames,
        ["archive"],
      );
    });

    it("remembers the update names of a held type the entries leave out", () => {
      globalThis.Hologram.sync.model[DOC].updateNames = ["archive"];

      Model.replaceRules({});

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].formerUpdateNames,
        ["archive"],
      );
    });

    it("keeps a removed update name across a later refresh", () => {
      globalThis.Hologram.sync.model[DOC].formerUpdateNames = ["archive"];

      Model.replaceRules({});

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].formerUpdateNames,
        ["archive"],
      );
    });

    it("forgets a removed update name the new rules bring back", () => {
      globalThis.Hologram.sync.model[DOC].formerUpdateNames = ["archive"];

      Model.replaceRules({
        [DOC]: {
          derived: {},
          inverses: {},
          operations: ["archive"],
          policy: {},
          updateNames: ["archive"],
          verdicts: {},
        },
      });

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].formerUpdateNames,
        [],
      );
    });

    it("takes a held type's rules from its entry", () => {
      const policy = {
        read: [
          readRule([
            ["public", "==", true],
            ["archived", "==", false],
          ]),
        ],
      };

      Model.replaceRules({
        [DOC]: {derived: {}, inverses: {}, operations: [], policy},
      });

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].policy,
        policy,
      );
    });

    // A verdict key moves with the rules it answers, so the entry's replace the bundle's whole.
    it("takes a held type's verdict entries from its entry", () => {
      const verdicts = {
        delete: {reads: [DOC], verdict: "delete:00112233aabbccdd"},
      };

      globalThis.Hologram.sync.model[DOC].verdicts = {
        read: {reads: [], verdict: "read:44556677aabbccdd"},
      };

      Model.replaceRules({
        [DOC]: {
          derived: {},
          inverses: {},
          operations: [],
          policy: {},
          verdicts,
        },
      });

      assert.deepStrictEqual(
        globalThis.Hologram.sync.model[DOC].verdicts,
        verdicts,
      );
    });

    it("takes the update names of a held type's entry", () => {
      globalThis.Hologram.sync.model[DOC].updateNames = ["archive"];

      Model.replaceRules({
        [DOC]: {
          derived: {},
          inverses: {},
          operations: [],
          policy: {},
          updateNames: ["approve"],
          verdicts: {},
        },
      });

      assert.deepStrictEqual(globalThis.Hologram.sync.model[DOC].updateNames, [
        "approve",
      ]);
    });

    it("drops the update names of a held type its entry carries none for", () => {
      globalThis.Hologram.sync.model[DOC].updateNames = ["archive"];

      Model.replaceRules({
        [DOC]: {
          derived: {},
          inverses: {},
          operations: [],
          policy: {},
          verdicts: {},
        },
      });

      assert.equal(globalThis.Hologram.sync.model[DOC].updateNames, undefined);
    });

    it("drops the update names of a held type the entries leave out", () => {
      globalThis.Hologram.sync.model[DOC].updateNames = ["archive"];

      Model.replaceRules({});

      assert.equal(globalThis.Hologram.sync.model[DOC].updateNames, undefined);
    });

    // The bundle's own code can still ask about an operation the new build dropped, and is denied
    // it by the rules - none - rather than refused as one the type never declared.
    it("joins the operations its entry names to a held type's own", () => {
      Model.replaceRules({
        [DOC]: {derived: {}, inverses: {}, operations: ["publish"], policy: {}},
      });

      assert.deepStrictEqual(globalThis.Hologram.sync.model[DOC].operations, [
        "archive",
        "publish",
      ]);
    });

    // The bundle's own code can still read a field the new build dropped, so nothing is taken
    // away, and one the entry adds joins the bundle's.
    it("adds a held type's derived fields and inverses, removing none", () => {
      const shout = {definition: {value: "c"}, kind: "scalar", type: "string"};
      const notes = {
        forward: "doc",
        reference: true,
        sort: [],
        toMany: true,
        type: TASK,
      };

      Model.replaceRules({
        [DOC]: {
          derived: {shout},
          inverses: {notes},
          operations: [],
          policy: {},
        },
      });

      const doc = globalThis.Hologram.sync.model[DOC];

      assert.deepStrictEqual(Object.keys(doc.derived), [
        "kept",
        "label",
        "shout",
      ]);

      assert.deepStrictEqual(doc.derived.shout, shout);
      assert.deepStrictEqual(Object.keys(doc.inverses), [
        "kept_notes",
        "notes",
      ]);
    });

    it("keeps everything else of a held type the bundle baked", () => {
      Model.replaceRules({
        [DOC]: {
          attributes: {id: "id"},
          derived: {},
          inverses: {},
          operations: [],
          policy: {},
        },
      });

      assert.deepStrictEqual(globalThis.Hologram.sync.model[DOC].attributes, {
        archived: "boolean",
        id: "id",
        public: "boolean",
      });
    });

    // Left out, a type declares no rule and no role - the server's default deny - and so no verdict.
    it("takes away the rules and verdict entries of a held type the entries leave out, keeping its operations", () => {
      Model.replaceRules({});

      const doc = globalThis.Hologram.sync.model[DOC];

      assert.deepStrictEqual(doc.policy, {});
      assert.deepStrictEqual(doc.verdicts, {});
      assert.deepStrictEqual(doc.operations, ["archive"]);
    });

    // Rules a deploy added can read a type the bundle never carried, whose rows arrive with them.
    it("takes the whole entry of a type the client does not hold", () => {
      const folder = {
        attributes: {archived: "boolean", id: "id"},
        constraints: {},
        defaults: {},
        derived: {},
        inverses: {},
        operations: [],
        policy: {},
        relationships: {},
      };

      Model.replaceRules({[FOLDER]: folder});

      assert.deepStrictEqual(globalThis.Hologram.sync.model[FOLDER], folder);
    });

    // A frame carries JSON, so the terms the bundle would have spelled as JavaScript arrive
    // serialized, and are taken in as the bundle bakes them.
    it("takes in the serialized terms among a new type's defaults and constraints", () => {
      Model.replaceRules({
        [FOLDER]: {
          attributes: {
            archived: "boolean",
            count: "integer",
            id: "id",
            name: "string",
          },
          constraints: {
            count: {min: [4, "i1"]},
            name: {
              format: {
                opts: [
                  4,
                  {
                    t: "l",
                    d: ["adotall", {t: "t", d: ["anewline", "aanycrlf"]}],
                  },
                ],
                parsed: "@",
                source: "@",
              },
              optional: true,
            },
          },
          defaults: {archived: [4, "afalse"]},
          derived: {},
          inverses: {},
          operations: [],
          policy: {},
          relationships: {},
        },
      });

      const folder = globalThis.Hologram.sync.model[FOLDER];

      assert.deepStrictEqual(folder.defaults, {archived: Type.boolean(false)});

      assert.deepStrictEqual(folder.constraints, {
        count: {min: Type.integer(1)},
        name: {
          format: {
            opts: Type.list([
              Type.atom("dotall"),
              Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
            ]),
            parsed: "@",
            source: "@",
          },
          optional: true,
        },
      });
    });

    it("answers the inverses of a to-many the entries added", () => {
      const inverse = (forward, reference) => ({
        forward,
        reference,
        sort: [],
        toMany: true,
        type: TASK,
      });

      const entry = {
        derived: {},
        inverses: {
          holders: inverse("docs", false),
          kept_notes: inverse("doc", true),
          other_notes: inverse("other_doc", true),
        },
        operations: [],
        policy: {},
      };

      assert.deepStrictEqual(Model.replaceRules({[DOC]: entry}), [
        {name: "holders", type: DOC},
      ]);

      assert.deepStrictEqual(Model.replaceRules({[DOC]: entry}), []);
    });

    describe("with a derived field the client holds", () => {
      const inverse = {
        forward: "docs",
        reference: false,
        sort: [],
        toMany: true,
        type: TASK,
      };

      const own = {definition: {value: "a"}, kind: "scalar", type: "string"};
      const handed = {...own, definition: {value: "b"}};

      const replace = (entry) =>
        Model.replaceRules({
          [DOC]: {
            derived: {},
            inverses: {},
            operations: [],
            policy: {},
            ...entry,
          },
        });

      it("keeps it when the entry defines it anew, and has permission checks read the entry's", () => {
        replace({derived: {label: handed}});

        assert.deepStrictEqual(Model.derivedField(DOC, "label"), own);

        assert.deepStrictEqual(Model.checkedDerivedField(DOC, "label"), handed);
      });

      it("has permission checks read a big integer literal of the entry's as a BigInt", () => {
        const definition = {value: {$integer: "9007199254740993"}};

        replace({
          derived: {label: {definition, kind: "scalar", type: "integer"}},
        });

        assert.deepStrictEqual(
          Model.checkedDerivedField(DOC, "label").definition,
          {value: 9007199254740993n},
        );
      });

      it("keeps it when its name is an inverse in the entry, and has permission checks read the inverse", () => {
        assert.deepStrictEqual(replace({inverses: {label: inverse}}), []);

        assert.deepStrictEqual(Model.derivedField(DOC, "label"), own);
        assert.notProperty(Model.inverses(DOC), "label");

        assert.isNull(Model.checkedDerivedField(DOC, "label"));

        assert.deepStrictEqual(Model.checkedInverse(DOC, "label"), {
          ...inverse,
          isRedefined: true,
        });
      });

      it("has permission checks read it again once later rules define it the same", () => {
        replace({derived: {label: handed}});
        replace({derived: {label: own}});

        assert.deepStrictEqual(Model.checkedDerivedField(DOC, "label"), own);
      });

      it("has permission checks read it again once its name is no inverse in later rules", () => {
        replace({inverses: {label: inverse}});
        replace({derived: {label: own}});

        assert.deepStrictEqual(Model.checkedDerivedField(DOC, "label"), own);
        assert.isUndefined(Model.checkedInverse(DOC, "label"));
      });

      it("has permission checks read it again once later rules leave the type out", () => {
        replace({derived: {label: handed}});
        Model.replaceRules({});

        assert.deepStrictEqual(Model.checkedDerivedField(DOC, "label"), own);
      });
    });

    describe("with an inverse the client holds", () => {
      const own = {
        forward: "docs",
        reference: false,
        sort: [["id", "asc"]],
        toMany: true,
        type: TASK,
      };

      const replace = (inverses) =>
        Model.replaceRules({
          [DOC]: {derived: {}, inverses, operations: [], policy: {}},
        });

      beforeEach(() => {
        globalThis.Hologram.sync.model[DOC].inverses = {tasks: own};
        Model.reset();
      });

      it("keeps it when the entry's reverses another relationship, and has permission checks read the entry's", () => {
        const handed = {...own, forward: "old_docs"};

        assert.deepStrictEqual(replace({tasks: handed}), []);
        assert.deepStrictEqual(Model.inverses(DOC), {tasks: own});

        assert.deepStrictEqual(Model.checkedInverse(DOC, "tasks"), {
          ...handed,
          isRedefined: true,
        });

        assert.isFalse(Model.isForeignInverse(DOC, "tasks", [TASK, "docs"]));
        assert.isTrue(Model.isForeignInverse(DOC, "tasks", [TASK, "old_docs"]));
      });

      it("has permission checks read the entry's when it reverses another type", () => {
        replace({tasks: {...own, type: FOLDER}});

        assert.deepStrictEqual(Model.inverses(DOC), {tasks: own});
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.equal(Model.checkedInverse(DOC, "tasks").type, FOLDER);
      });

      it("keeps it when its name is a derived field in the entry, and has permission checks read the derived field", () => {
        const derived = {
          definition: {value: "b"},
          kind: "scalar",
          type: "string",
        };

        Model.replaceRules({
          [DOC]: {
            derived: {tasks: derived},
            inverses: {},
            operations: [],
            policy: {},
          },
        });

        assert.deepStrictEqual(Model.inverses(DOC), {tasks: own});
        assert.isNull(Model.derivedField(DOC, "tasks"));

        assert.isUndefined(Model.checkedInverse(DOC, "tasks"));

        assert.deepStrictEqual(
          Model.checkedDerivedField(DOC, "tasks"),
          derived,
        );
      });

      it("keeps it whole when the entry's reverses the same in another order, as one row", () => {
        replace({tasks: {...own, sort: [["title", "desc"]], toMany: false}});

        assert.deepStrictEqual(Model.inverses(DOC), {tasks: own});
        assert.deepStrictEqual(Model.checkedInverse(DOC, "tasks"), own);
      });

      it("has permission checks read it again once later rules reverse the same", () => {
        replace({tasks: {...own, forward: "old_docs"}});
        replace({tasks: own});

        assert.deepStrictEqual(Model.checkedInverse(DOC, "tasks"), own);
      });

      it("has permission checks read it again once later rules leave the type out", () => {
        replace({tasks: {...own, forward: "old_docs"}});
        Model.replaceRules({});

        assert.deepStrictEqual(Model.checkedInverse(DOC, "tasks"), own);
      });
    });

    it("answers from the replaced entries from then on", () => {
      Model.entry(DOC);

      const shout = {definition: {value: "c"}, kind: "scalar", type: "string"};

      Model.replaceRules({
        [DOC]: {
          derived: {shout},
          inverses: {},
          operations: [],
          policy: {},
        },
      });

      assert.deepStrictEqual(Model.entry(DOC).derived.shout, shout);
    });
  });

  describe("serializedEntries()", () => {
    const FOLDER = "MyApp.Folder";

    const folder = {
      attributes: {
        archived: "boolean",
        count: "integer",
        due_on: "date",
        id: "id",
        name: "string",
        note: "string",
        opened_at: "datetime",
        score: "float",
        title: "string",
      },
      constraints: {
        count: {
          in: {first: 0, last: 100, step: 5},
          max: Type.integer(10),
          min: Type.integer(1),
        },
        due_on: {
          max: Type.struct("Date", [
            [Type.atom("calendar"), Type.alias("Calendar.ISO")],
            [Type.atom("day"), Type.integer(31)],
            [Type.atom("month"), Type.integer(12)],
            [Type.atom("year"), Type.integer(2030)],
          ]),
        },
        score: {max: Type.float(5.0), min: Type.integer(0)},
        name: {
          format: {
            opts: Type.list([
              Type.atom("dotall"),
              Type.tuple([Type.atom("newline"), Type.atom("anycrlf")]),
            ]),
            parsed: "@",
            source: "@",
          },
          optional: true,
        },
      },
      defaults: {
        archived: Type.boolean(false),
        note: Type.nil(),
        opened_at: Type.struct("DateTime", [
          [Type.atom("calendar"), Type.alias("Calendar.ISO")],
          [Type.atom("day"), Type.integer(1)],
          [Type.atom("hour"), Type.integer(9)],
          [
            Type.atom("microsecond"),
            Type.tuple([Type.integer(0), Type.integer(6)]),
          ],
          [Type.atom("minute"), Type.integer(30)],
          [Type.atom("month"), Type.integer(1)],
          [Type.atom("second"), Type.integer(0)],
          [Type.atom("std_offset"), Type.integer(0)],
          [Type.atom("time_zone"), Type.bitstring("Etc/UTC")],
          [Type.atom("utc_offset"), Type.integer(0)],
          [Type.atom("year"), Type.integer(2026)],
          [Type.atom("zone_abbr"), Type.bitstring("UTC")],
        ]),
        score: Type.float(2.5),
        title: Type.bitstring("untitled"),
      },
      derived: {},
      inverses: {},
      operations: [],
      policy: {read: [{predicates: [], to: null, via: null}]},
      relationships: {},
    };

    // A tab whose bundle never held the type takes the entry in as the bundle that baked it holds
    // it - which is what handing the group's rules to a tab built with others comes down to.
    it("hands over each entry the way replaceRules() takes it in", () => {
      globalThis.Hologram.sync = {model: {[FOLDER]: folder}};

      const entries = Model.serializedEntries();

      globalThis.Hologram.sync = {model: {}};

      Model.replaceRules(entries);

      assert.deepStrictEqual(globalThis.Hologram.sync.model[FOLDER], folder);
    });
  });

  // IMPORTANT!
  // The messages here are the server's, pinned by the same-named cases in describe
  // "validate_operation!/2" of test/elixir/hologram/policy_test.exs, and the lists by its
  // "framework_operations/0" and "job_operations/0". Always update both together.
  describe("validateOperation()", () => {
    it("names the framework's seven operations, sorted", () => {
      assert.deepEqual(Model.frameworkOperations, [
        "create",
        "delete",
        "grant_role",
        "read",
        "read_roles",
        "revoke_role",
        "update",
      ]);
    });

    it("names the operations of job types alone", () => {
      assert.deepEqual(Model.jobOperations, ["cancel"]);
    });

    it("passes every framework operation on a type whose entry lists none", () => {
      for (const operation of Model.frameworkOperations) {
        Model.validateOperation(TASK, Type.atom(operation));
      }
    });

    it("passes an operation the type's allow lines name", () => {
      Model.validateOperation(PROJECT, Type.atom("archive"));
    });

    it("passes a job operation on a job type whose entry lists none", () => {
      Model.validateOperation(NOTIFY, Type.atom("cancel"));
    });

    it("passes a job operation an entity type that is not a job type carries as a name", () => {
      globalThis.Hologram.sync.model[PROJECT].operations.push("cancel");

      Model.validateOperation(PROJECT, Type.atom("cancel"));
    });

    // Telling a job type takes the entry, and a job type declaring no rule may have none.
    it("passes a job operation on a type with no entry", () => {
      Model.validateOperation("MyApp.Unmodelled", Type.atom("cancel"));
    });

    it("raises on a job operation for an entity type that is not a job type", () => {
      assertBoxedError(
        () => Model.validateOperation(TASK, Type.atom("cancel")),
        "Hologram.MisuseError",
        "unknown operation :cancel for MyApp.Task - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry no name",
      );
    });

    it("raises on a job operation for an entry without framework fields", () => {
      delete globalThis.Hologram.sync.model[TASK].frameworkFields;

      assertBoxedError(
        () => Model.validateOperation(TASK, Type.atom("cancel")),
        "Hologram.MisuseError",
        "unknown operation :cancel for MyApp.Task - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry no name",
      );
    });

    // The build lists the framework's operations in the entry too, and none of them is a name.
    it("lists the job operations among the framework's for a job type", () => {
      globalThis.Hologram.sync.model[NOTIFY].operations = [
        "cancel",
        ...Model.frameworkOperations,
      ];

      assertBoxedError(
        () => Model.validateOperation(NOTIFY, Type.atom("pin")),
        "Hologram.MisuseError",
        `unknown operation :pin for ${NOTIFY} - the framework's operations are :cancel, :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry no name`,
      );
    });

    it("passes a role tuple naming a role the type declares", () => {
      Model.validateOperation(
        PROJECT,
        Type.tuple([Type.atom("grant_role"), Type.atom("editor")]),
      );
    });

    it("passes an update tuple naming a field an update of the entity type sets", () => {
      Model.validateOperation(
        TASK,
        Type.tuple([Type.atom("update"), Type.atom("title")]),
      );

      Model.validateOperation(
        TASK,
        Type.tuple([Type.atom("update"), Type.atom("project")]),
      );
    });

    it("passes an update tuple naming a list of fields an update of the entity type sets", () => {
      Model.validateOperation(
        TASK,
        Type.tuple([
          Type.atom("update"),
          Type.list([Type.atom("title"), Type.atom("tags")]),
        ]),
      );
    });

    it("raises on an operation no allow line on the type names", () => {
      assertBoxedError(
        () => Model.validateOperation(PROJECT, Type.atom("pin")),
        "Hologram.MisuseError",
        "unknown operation :pin for MyApp.Project - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry the names :archive and :publish",
      );
    });

    it("raises on an operation for a type whose allow lines name none of their own", () => {
      assertBoxedError(
        () => Model.validateOperation(TASK, Type.atom("archive")),
        "Hologram.MisuseError",
        "unknown operation :archive for MyApp.Task - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry no name",
      );
    });

    it("raises on a role tuple naming a role the type does not declare", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            PROJECT,
            Type.tuple([Type.atom("grant_role"), Type.atom("editr")]),
          ),
        "Hologram.MisuseError",
        "unknown role :editr in {:grant_role, :editr} for MyApp.Project - declared roles are: :editor, :owner",
      );
    });

    it("raises on a role tuple for a type declaring no role", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            TASK,
            Type.tuple([Type.atom("revoke_role"), Type.atom("editor")]),
          ),
        "Hologram.MisuseError",
        "unknown role :editor in {:revoke_role, :editor} for MyApp.Task - it declares no role",
      );
    });

    it("raises on an update tuple naming a field no update of the entity type sets", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            TASK,
            Type.tuple([Type.atom("update"), Type.atom("project_id")]),
          ),
        "Hologram.MisuseError",
        "unknown field :project_id in {:update, :project_id} for MyApp.Task - the fields an update sets are :done, :due_on, :internal_notes, :position, :project, :starts_at, :status, :tags, :title, :weight",
      );
    });

    it("raises on an update list naming a field no update of the entity type sets", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            TASK,
            Type.tuple([
              Type.atom("update"),
              Type.list([Type.atom("title"), Type.atom("updated_at")]),
            ]),
          ),
        "Hologram.MisuseError",
        "unknown field :updated_at in {:update, [:title, :updated_at]} for MyApp.Task - the fields an update sets are :done, :due_on, :internal_notes, :position, :project, :starts_at, :status, :tags, :title, :weight",
      );
    });

    it("raises on an update tuple naming a field that is neither an atom nor a list", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            TASK,
            Type.tuple([Type.atom("update"), Type.bitstring("title")]),
          ),
        "Hologram.MisuseError",
        'unknown operation {:update, "title"} for MyApp.Task - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}',
      );
    });

    it("raises on an update tuple naming an improper list", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            TASK,
            Type.tuple([
              Type.atom("update"),
              Type.improperList([Type.atom("title"), Type.atom("tags")]),
            ]),
          ),
        "Hologram.MisuseError",
        "unknown operation {:update, [:title | :tags]} for MyApp.Task - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}",
      );
    });

    it("raises on an update list naming no field", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            TASK,
            Type.tuple([Type.atom("update"), Type.list([])]),
          ),
        "Hologram.MisuseError",
        "unknown operation {:update, []} for MyApp.Task - {:update, fields} names at least one field",
      );
    });

    it("raises on an update tuple naming a relationship a job's framework fills", () => {
      declareActorRelationship();

      assertBoxedError(
        () =>
          Model.validateOperation(
            NOTIFY,
            Type.tuple([Type.atom("update"), Type.atom("actor")]),
          ),
        "Hologram.MisuseError",
        `unknown field :actor in {:update, :actor} for ${NOTIFY} - the fields an update sets are :project, :reason`,
      );
    });

    it("raises on an update tuple naming a job's framework attribute", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            NOTIFY,
            Type.tuple([Type.atom("update"), Type.atom("status")]),
          ),
        "Hologram.MisuseError",
        `unknown field :status in {:update, :status} for ${NOTIFY} - the fields an update sets are :reason`,
      );
    });

    // A type with no entry stands for one declaring nothing, the server's fieldless fixture.
    it("raises on an update tuple for an entity type no update sets a field of", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            "MyApp.Fieldless",
            Type.tuple([Type.atom("update"), Type.atom("title")]),
          ),
        "Hologram.MisuseError",
        "unknown field :title in {:update, :title} for MyApp.Fieldless - it has no field an update sets",
      );
    });

    it("raises on a tuple whose name is not a grant lifecycle operation", () => {
      assertBoxedError(
        () =>
          Model.validateOperation(
            PROJECT,
            Type.tuple([Type.atom("publish"), Type.atom("editor")]),
          ),
        "Hologram.MisuseError",
        "unknown operation {:publish, :editor} for MyApp.Project - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}",
      );
    });
  });

  describe("own()", () => {
    it("returns the value an object holds under its own key", () => {
      assert.strictEqual(Model.own({title: "string"}, "title"), "string");
    });

    it("returns undefined for a name the object does not hold", () => {
      assert.isUndefined(Model.own({title: "string"}, "body"));
    });

    it("returns undefined for a name every object inherits", () => {
      assert.isUndefined(Model.own({title: "string"}, "constructor"));
    });
  });

  describe("pathTarget()", () => {
    beforeEach(() => {
      globalThis.Hologram.sync.model[PROJECT].relationships = {
        owner: {optional: false, toMany: false, type: "MyApp.User"},
      };

      Model.reset();
    });

    it("follows one relationship", () => {
      assert.equal(Model.pathTarget(TASK, ["project"]), PROJECT);
    });

    it("follows several relationships", () => {
      assert.equal(Model.pathTarget(TASK, ["project", "owner"]), "MyApp.User");
    });

    it("follows a to-many to the type its rows are", () => {
      assert.equal(Model.pathTarget(TASK, ["tags"]), "MyApp.Tag");
    });

    it("follows an inverse to the type its rows are", () => {
      globalThis.Hologram.sync.model[PROJECT].inverses = {
        tasks: {
          forward: "project",
          reference: true,
          sort: [],
          toMany: true,
          type: TASK,
        },
      };

      Model.reset();

      assert.equal(Model.pathTarget(TASK, ["project", "tasks"]), TASK);
    });

    it("follows a redefined inverse to the type the rules read, for a permission check alone", () => {
      const inverse = {
        forward: "project",
        reference: true,
        sort: [],
        toMany: true,
        type: TASK,
      };

      const model = globalThis.Hologram.sync.model[PROJECT];
      model.inverses = {tasks: inverse};
      model.redefinedInverses = {tasks: {...inverse, type: "MyApp.Tag"}};

      Model.reset();

      const names = ["project", "tasks"];

      assert.equal(Model.pathTarget(TASK, names), TASK);
      assert.equal(Model.pathTarget(TASK, names, {isCheck: true}), "MyApp.Tag");
    });

    // A name every object inherits is no relationship, so the inverse of that name is the one read.
    it("follows an inverse named like a prototype property", () => {
      globalThis.Hologram.sync.model[PROJECT].inverses = {
        toString: {
          forward: "project",
          reference: true,
          sort: [],
          toMany: true,
          type: TASK,
        },
      };

      Model.reset();

      assert.equal(Model.pathTarget(TASK, ["project", "toString"]), TASK);
    });
  });

  describe("relationships()", () => {
    it("returns the type's relationships with their cardinality and target", () => {
      assert.deepEqual(Model.relationships(TASK), {
        project: {optional: false, toMany: false, type: "MyApp.Project"},
        tags: {optional: true, toMany: true, type: "MyApp.Tag"},
      });
    });
  });
});
