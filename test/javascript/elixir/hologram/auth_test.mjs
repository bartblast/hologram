"use strict";

import {
  assert,
  assertBatchLimit,
  assertBoxedError,
  assertWriteRefusedInProcess,
  defineRuntimeGlobals,
  sinon,
} from "../../support/helpers.mjs";

import * as Elixir_Hologram_Auth from "../../../../assets/js/elixir/hologram/auth.mjs";
import {
  deriveGrantId,
  grantEntry,
  grantId,
  refuseDeniedChange,
  loggedInWriteMessage,
  trustedWriteMessage,
  unqualifiedRoleMessage,
} from "../../../../assets/js/elixir/hologram/auth.mjs";
import Batches from "../../../../assets/js/batches.mjs";
import Bitstring from "../../../../assets/js/bitstring.mjs";
import Clock from "../../../../assets/js/clock.mjs";
import * as Elixir_Hologram_DB from "../../../../assets/js/elixir/hologram/db.mjs";
import Interpreter from "../../../../assets/js/interpreter.mjs";
import LocalDatabase from "../../../../assets/js/local_database.mjs";
import Model from "../../../../assets/js/model.mjs";
import Type from "../../../../assets/js/type.mjs";
import Utils from "../../../../assets/js/utils.mjs";

defineRuntimeGlobals();

// Client-only: it reads the grants and rules of the client's own database and model. The server's side is covered
// by policy/evaluator_test.exs, auth_test.exs and auth/role_grant_test.exs in test/elixir/hologram/.
describe("Elixir_Hologram_Auth", () => {
  // Mirrors test/elixir/hologram/policy/evaluator_test.exs, case for case and in the same order:
  // that suite pins the evaluator the server checks permissions with, and this one pins the client
  // against it. What differs is where the two halves come from - rules from the build's model
  // entry, grant rows from the pot - so the reference's injected checker becomes a row present or
  // absent here.
  //
  // The cases this side alone has (unboxing, the store's own spelling of a type, rows the client
  // does not hold) follow the mirrored ones, in their own group. The role checks close the block and
  // mirror test/elixir/hologram/auth_test.exs instead, sharing this block's model and rows.
  describe("permission checks", () => {
    let originalSync;

    const ADMIN = "MyApp.Roles.Admin";
    const DOCUMENT = "MyApp.Document";
    const FOLDER = "MyApp.Folder";
    const GRANT = "Hologram.Auth.RoleGrant";
    const SUPPORT = "MyApp.Roles.Support";
    const TAG = "MyApp.Tag";
    const USER = "MyApp.User";

    const ALICE = "02wSyz8E9khZO7aC2RayBN";
    const BOB = "02wSyz8E9khZO7aC2RayBO";
    const DOC = "02wSyz8E9khZO7aC2RayBW";
    const FOLDER_ID = "02wSyz8E9khZO7aC2RayBX";
    const PARENT_ID = "02wSyz8E9khZO7aC2RayBY";
    const OTHER_DOC = "02wSyz8E9khZO7aC2RayBZ";
    const TAG_ID = "02wSyz8E9khZO7aC2RayBa";

    const can = Elixir_Hologram_Auth["can?/3"];

    const rule = (overrides = {}) => ({
      predicates: [],
      to: null,
      via: null,
      ...overrides,
    });

    const document = (overrides = {}) =>
      Model.box(DOCUMENT, {
        author_id: null,
        count: null,
        due_on: null,
        folder_id: null,
        held_at: null,
        id: DOC,
        priority: null,
        public: false,
        rating: null,
        released_on: null,
        stage: null,
        status: null,
        summary: null,
        title: null,
        ...overrides,
      });

    const updateOf = (fields) => Type.tuple([Type.atom("update"), fields]);

    const SHAPE_MESSAGE =
      "can? takes an operation atom, a {:grant_role, role} / {:revoke_role, role} tuple or an {:update, field} / {:update, fields} tuple";

    const grantRow = (overrides) => ({
      id: `grant-${Object.values(overrides).join("-")}`,
      entity_id: null,
      entity_type: null,
      role: "viewer",
      user_id: ALICE,
      ...overrides,
    });

    const defineModel = (
      policy = {},
      folderPolicy = {},
      globalRoles = {},
      tagPolicy = {},
    ) => {
      globalThis.Hologram.sync = {
        expandedRoles: globalRoles,
        model: {
          [DOCUMENT]: {
            attributes: {
              author_id: "id",
              count: "integer",
              due_on: "date",
              held_at: "datetime",
              id: "id",
              priority: "integer",
              public: "boolean",
              rating: "float",
              released_on: "date",
              stage: "enum",
              status: "enum",
              summary: "string",
              title: "string",
            },
            // Module42's derived fields, renamed onto this model, read in a rule as the reference
            // reads them - late is this side's own, for a string ordered inside a definition.
            derived: {
              count_ratio: {
                definition: {name: "count"},
                kind: "scalar",
                type: "float",
                values: null,
              },
              either: {
                definition: {
                  condition: [
                    {
                      or: [
                        [["title", "==", "public"]],
                        [[["folder", "archived"], "==", false]],
                      ],
                    },
                  ],
                },
                kind: "scalar",
                type: "boolean",
                values: null,
              },
              folder_hidden: {
                definition: {condition: [[["folder", "archived"], "==", true]]},
                kind: "scalar",
                type: "boolean",
                values: null,
              },
              folder_pick: {
                definition: {
                  else: {value: "open"},
                  if: [[["folder", "archived"], "==", true]],
                  then: {value: "closed"},
                },
                kind: "scalar",
                type: "string",
                values: null,
              },
              folder_label: {
                definition: {
                  concat: [{name: ["folder", "name"]}, {value: "!"}],
                },
                kind: "scalar",
                type: "string",
                values: null,
              },
              label: {
                definition: {concat: [{name: "title"}, {value: "!"}]},
                kind: "scalar",
                type: "string",
                values: null,
              },
              late: {
                definition: {condition: [["title", ">", "Banana"]]},
                kind: "scalar",
                type: "boolean",
                values: null,
              },
              named_like_folder: {
                definition: {
                  condition: [["title", "==", {attribute: ["folder", "name"]}]],
                },
                kind: "scalar",
                type: "boolean",
                values: null,
              },
              pick: {
                definition: {
                  else: {name: ["folder", "name"]},
                  if: [["title", "==", "public"]],
                  then: {value: "a"},
                },
                kind: "scalar",
                type: "string",
                values: null,
              },
              rank: {
                definition: {
                  else: {value: "low"},
                  if: [["priority", ">", 5]],
                  then: {value: "high"},
                },
                kind: "scalar",
                type: "enum",
                values: ["high", "low"],
              },
              shout: {
                definition: {concat: [{name: "label"}, {value: "!"}]},
                kind: "scalar",
                type: "string",
                values: null,
              },
              visible: {
                definition: {condition: [["folder_hidden", "==", false]]},
                kind: "scalar",
                type: "boolean",
                values: null,
              },
            },
            enumValues: {
              stage: ["draft", "review", "published"],
              status: ["draft", "review", "published"],
            },
            expandedRoles: {
              editor: ["editor", "owner"],
              owner: ["owner"],
              viewer: ["viewer"],
            },
            operations: [
              "archive",
              "create",
              "delete",
              "grant_role",
              "read",
              "read_roles",
              "revoke_role",
              "update",
            ],
            policy: policy,
            relationships: {
              folder: {toMany: false, type: FOLDER},
              tags: {toMany: true, type: TAG},
            },
            roles: ["editor", "owner", "viewer"],
            serverOnly: [],
          },
          [FOLDER]: {
            attributes: {
              id: "id",
              archived: "boolean",
              kind: "enum",
              name: "string",
              opened_on: "date",
              size: "integer",
            },
            // Shout stands in for Module42's origin row, the server's path end, and late is this side's
            // own, for a string ordered inside a delegated row's definition. Recent documents is a
            // bounded set, which only the server's verdict answers a quantifier over.
            derived: {
              late: {
                definition: {condition: [["name", ">", "Banana"]]},
                kind: "scalar",
                type: "boolean",
                values: null,
              },
              recent_documents: {
                definition: {
                  query: {
                    cardinality: "set",
                    entity: DOCUMENT,
                    filter: [],
                    include: {},
                    skip: null,
                    sort: [
                      ["title", "desc"],
                      ["id", "asc"],
                    ],
                    source: {chain: ["documents"], owner: FOLDER},
                    take: 2,
                  },
                },
                entity: DOCUMENT,
                kind: "set",
              },
              shout: {
                definition: {concat: [{name: "name"}, {value: "!!"}]},
                kind: "scalar",
                type: "string",
                values: null,
              },
              size_ratio: {
                definition: {name: "size"},
                kind: "scalar",
                type: "float",
                values: null,
              },
            },
            enumValues: {kind: ["low", "medium", "high"]},
            expandedRoles: {},
            inverses: {
              documents: {
                forward: "folder",
                reference: true,
                toMany: true,
                type: DOCUMENT,
              },
            },
            policy: folderPolicy,
            relationships: {parent: {toMany: false, type: FOLDER}},
            roles: [],
            serverOnly: [],
          },
          [TAG]: {
            attributes: {id: "id", name: "string"},
            expandedRoles: {},
            inverses: {
              documents: {
                forward: "tags",
                reference: false,
                toMany: true,
                type: DOCUMENT,
              },
            },
            policy: tagPolicy,
            relationships: {},
            roles: [],
            serverOnly: [],
          },
          // USER has no entry of its own, and that is what a real build looks like: the model
          // carries a type when browser code reaches it, and the grant rows are read by the
          // framework, not by a query naming the user type. Nothing here asks the target anything - the relationship is what makes user_id
          // a reference field rather than an attribute, which is the shape a grant row has.
          [GRANT]: {
            attributes: {
              id: "id",
              entity_id: "id",
              entity_type: "enum",
              role: "enum",
            },
            expandedRoles: {},
            policy: {},
            relationships: {user: {toMany: false, type: USER}},
            roles: [],
            serverOnly: [],
          },
        },
      };

      Model.reset();
    };

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;

      defineModel();
      LocalDatabase.reset();
    });

    afterEach(() => {
      globalThis.Hologram.sync = originalSync;
    });

    // Mirrors "grants?/5" - which rule of which operation is asked at all.
    describe("grants?/5", () => {
      it("returns false for an operation with no rules", () => {
        defineModel({});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({public: true})),
          Type.boolean(false),
        );
      });

      it("returns true when any rule of the operation matches", () => {
        defineModel({
          read: [
            rule({predicates: [["priority", ">=", 3]]}),
            rule({predicates: [["public", "==", true]]}),
          ],
        });

        assert.deepStrictEqual(
          can(
            Type.nil(),
            Type.atom("read"),
            document({priority: 1, public: true}),
          ),
          Type.boolean(true),
        );
      });

      it("returns false when no rule of the operation matches", () => {
        defineModel({
          read: [
            rule({predicates: [["priority", ">=", 3]]}),
            rule({predicates: [["public", "==", true]]}),
          ],
        });

        assert.deepStrictEqual(
          can(
            Type.nil(),
            Type.atom("read"),
            document({priority: 1, public: false}),
          ),
          Type.boolean(false),
        );
      });

      it("returns false for an operation other than the rules' one", () => {
        defineModel({read: [rule({predicates: [["public", "==", true]]})]});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("delete"), document({public: true})),
          Type.boolean(false),
        );
      });

      // A server enforcing rules other than the ones the bundle was built with hands them over, with
      // the derived fields they read, and the check answers by those from then on - the field as the
      // new build defines it, not as this tab last computed it.
      it("answers by rules and derived fields the server handed over in place of the bundle's", () => {
        defineModel({read: [rule({predicates: [["label", "==", "Plans!"]]})]});

        const plans = document({title: "Plans"});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), plans),
          Type.boolean(true),
        );

        Model.replaceRules({
          [DOCUMENT]: {
            derived: {
              label: {
                definition: {concat: [{name: "title"}, {value: "?"}]},
                kind: "scalar",
                type: "string",
                values: null,
              },
            },
            inverses: {},
            operations: [],
            policy: {read: [rule({predicates: [["label", "==", "Notes?"]]})]},
          },
        });

        // The bundle's rule granted this one, and the new rule doesn't.
        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), plans),
          Type.boolean(false),
        );

        // Granted only by the new rule over the field as the new build defines it.
        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({title: "Notes"})),
          Type.boolean(true),
        );
      });

      it("answers a per-role operation keyed by a tuple", () => {
        defineModel({"grant_role:viewer": [rule({to: [["own", ["editor"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: DOC,
            entity_type: DOCUMENT,
            role: "editor",
          }),
        );

        const operation = (role) =>
          Type.tuple([Type.atom("grant_role"), Type.atom(role)]);

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), operation("viewer"), document()),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), operation("editor"), document()),
          Type.boolean(false),
        );
      });

      // The folder's own create rule is open, so a delegation that asked it would grant either way.
      it("asks the related entity the operation a delegation names", () => {
        defineModel(
          {create: [rule({via: ["update", ["folder"]]})]},
          {
            create: [rule()],
            update: [rule({predicates: [["archived", "==", false]]})],
          },
        );

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("create"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(true),
        );

        LocalDatabase.putRow(FOLDER, {archived: true, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("create"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(false),
        );
      });
    });

    // Mirrors "rule_matches?/4" - whether one rule holds, which is where the value semantics live.
    describe("rule_matches?/4", () => {
      const reads = (rules, entity, userOrId = Type.nil()) => {
        defineModel({read: rules});

        return can(userOrId, Type.atom("read"), entity);
      };

      it("computes a derived field from the row a path in its definition reads", () => {
        const rules = [rule({predicates: [["folder_hidden", "==", true]]})];
        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {archived: true, id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));
        assert.deepStrictEqual(reads(rules, document()), Type.boolean(false));
      });

      it("computes a derived field reading another, nil where a string it joins is", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["shout", "==", "draft!!"]]})],
            document({title: "draft"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["shout", "==", null]]})],
            document({title: null}),
          ),
          Type.boolean(true),
        );
      });

      it("compares a derived enum by its declared order", () => {
        const rules = [rule({predicates: [["rank", "<", "low"]]})];

        assert.deepStrictEqual(
          reads(rules, document({priority: 9})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 1})),
          Type.boolean(false),
        );
      });

      it("takes a derived if's else branch when its condition reads nil", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["rank", "==", "low"]]})],
            document({priority: null}),
          ),
          Type.boolean(true),
        );
      });

      it("computes a derived field on the row a path leads to", () => {
        const rules = [
          rule({predicates: [[["folder", "shout"], "==", "Plans!!"]]}),
        ];

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Plans"});

        assert.deepStrictEqual(
          reads(rules, document({folder_id: FOLDER_ID})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(reads(rules, document()), Type.boolean(false));
      });

      it("requires every predicate of the rule to hold", () => {
        const rules = [
          rule({
            predicates: [
              ["public", "==", true],
              ["priority", ">=", 3],
            ],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document({priority: 3, public: true})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 1, public: true})),
          Type.boolean(false),
        );
      });

      it("matches a rule without predicates", () => {
        assert.deepStrictEqual(reads([rule()], document()), Type.boolean(true));
      });

      it("evaluates either alternative of a disjunction", () => {
        const rules = [
          rule({
            predicates: [
              {or: [[["public", "==", true]], [["priority", ">=", 3]]]},
            ],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document({priority: 1, public: true})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 3, public: false})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 1, public: false})),
          Type.boolean(false),
        );
      });

      it("evaluates a nested disjunction", () => {
        const rules = [
          rule({
            predicates: [
              {
                or: [
                  [
                    ["public", "==", true],
                    {or: [[["priority", "==", 1]], [["priority", "==", 2]]]},
                  ],
                  [["priority", ">=", 5]],
                ],
              },
            ],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document({priority: 2, public: true})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 5, public: false})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 3, public: true})),
          Type.boolean(false),
        );
      });

      it("evaluates equality with nil as a regular value", () => {
        const rules = [rule({predicates: [["priority", "==", null]]})];

        assert.deepStrictEqual(reads(rules, document()), Type.boolean(true));

        assert.deepStrictEqual(
          reads(rules, document({priority: 1})),
          Type.boolean(false),
        );
      });

      // A missing value is unequal to every value but another missing one, the acting user's id
      // included - a rule on an unset reference never grants a signed-in user.
      it("never equates a missing reference with the acting user", () => {
        const entity = document({author_id: null});
        const equalRules = [
          rule({predicates: [["author_id", "==", {actor: true}]]}),
        ];
        const unequalRules = [
          rule({predicates: [["author_id", "!=", {actor: true}]]}),
        ];

        assert.deepStrictEqual(
          reads(equalRules, entity, Type.bitstring(ALICE)),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(unequalRules, entity, Type.bitstring(ALICE)),
          Type.boolean(true),
        );
      });

      it("never equates a missing string with a literal", () => {
        const entity = document({title: null});

        assert.deepStrictEqual(
          reads([rule({predicates: [["title", "==", "draft"]]})], entity),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["title", "!=", "draft"]]})], entity),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["title", "in", ["draft"]]]})], entity),
          Type.boolean(false),
        );
      });

      it("never equates a missing number with zero", () => {
        const entity = document({priority: null});

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "==", 0]]})], entity),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "!=", 0]]})], entity),
          Type.boolean(true),
        );
      });

      it("evaluates inequality with nil as a regular value", () => {
        const rules = [rule({predicates: [["priority", "!=", 1]]})];

        assert.deepStrictEqual(reads(rules, document()), Type.boolean(true));

        assert.deepStrictEqual(
          reads(rules, document({priority: 1})),
          Type.boolean(false),
        );
      });

      it("evaluates membership with nil as a regular element", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["priority", "in", [null, 3]]]})],
            document(),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "in", [1, 3]]]})], document()),
          Type.boolean(false),
        );
      });

      it("evaluates negated membership with nil as a regular element", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["priority", "not_in", [1, 3]]]})],
            document(),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["priority", "not_in", [null, 3]]]})],
            document(),
          ),
          Type.boolean(false),
        );
      });

      it("evaluates ordering comparisons", () => {
        const entity = document({priority: 3});

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", ">=", 3]]})], entity),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "<=", 3]]})], entity),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", ">", 3]]})], entity),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "<", 3]]})], entity),
          Type.boolean(false),
        );
      });

      // The operators matter: comparing null with a number coerces it to zero in JavaScript, so a
      // check that only tried >= would pass whether the rule is honoured or not.
      it("never matches ordering comparisons against a missing value", () => {
        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", ">=", 3]]})], document()),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "<=", 3]]})], document()),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [["priority", "<", 3]]})], document()),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["priority", ">=", null]]})],
            document({priority: 3}),
          ),
          Type.boolean(false),
        );
      });

      // Temporal values are held as the strings the wire spells them with, and within years 0 to 9999
      // their character order is their calendar order.
      it("orders temporal values by their calendar semantics", () => {
        const entity = document({
          held_at: "2026-07-17T12:00:00.000000Z",
          released_on: "2026-07-17",
        });

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["held_at", ">", "2026-01-01T00:00:00.000000Z"]],
              }),
            ],
            entity,
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["released_on", "<", "2027-01-01"]]})],
            entity,
          ),
          Type.boolean(true),
        );
      });

      // Past years 0 to 9999 the characters stop ordering a date - -2 would sort after -1, and 10000
      // before 9999 - so a rule compares the years as numbers, as Date.compare/2 and
      // DateTime.compare/2 do in the reference, in a baked bound and against another attribute alike.
      it("orders dates and datetimes of a year below 0 or past 9999 by the day or instant", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["released_on", ">", "9999-12-31"]]})],
            document({released_on: "10000-01-01"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["released_on", ">", "9999-12-31"]]})],
            document({released_on: "9999-06-01"}),
          ),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["released_on", "<=", {attribute: "due_on"}]],
              }),
            ],
            document({due_on: "-0001-01-01", released_on: "-0002-01-01"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["held_at", "<", "-0001-01-01T00:00:00.000000Z"]],
              }),
            ],
            document({held_at: "-0002-06-01T00:00:00.000000Z"}),
          ),
          Type.boolean(true),
        );
      });

      // The type is the one the path ends at, declared on the row it reaches.
      it("orders a date a path reaches by its day", () => {
        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, opened_on: "10000-01-01"});

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [[["folder", "opened_on"], ">", "9999-12-31"]],
              }),
            ],
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(true),
        );
      });

      // Declared order, not label order: "published" is the LAST declared value of
      // ["draft", "review", "published"] while it sorts before "review" as a string, so a label
      // comparison would answer the other way.
      it("orders enum values by their declared position", () => {
        const rules = [rule({predicates: [["status", ">=", "review"]]})];

        assert.deepStrictEqual(
          reads(rules, document({status: "published"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({status: "draft"})),
          Type.boolean(false),
        );
      });

      // A rule and the filter mirroring it have to admit the same rows, so a string compares here
      // the way a query compares it - by its derived key, then by the value behind it.
      it("compares a string attribute by its sort key", () => {
        const rules = [rule({predicates: [["title", ">=", "m"]]})];

        assert.deepStrictEqual(
          reads(rules, document({title: "Mango"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({title: "Łódź"})),
          Type.boolean(false),
        );
      });

      // The baked model is a plain object, so a derived field named like one of Object.prototype's
      // properties must read as the string it holds rather than as the property.
      it("compares a derived string named like a prototype property by its sort key", () => {
        defineModel({read: [rule({predicates: [["toString", ">=", "m"]]})]});

        globalThis.Hologram.sync.model[DOCUMENT].derived.toString = {
          definition: {concat: [{name: "title"}, {value: "!"}]},
          kind: "scalar",
          type: "string",
          values: null,
        };

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({title: "Mango"})),
          Type.boolean(true),
        );
      });

      it("settles a string bound that shares a key by the value itself", () => {
        const rules = [rule({predicates: [["title", ">", "Zebra"]]})];

        assert.deepStrictEqual(
          reads(rules, document({title: "zebra"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({title: "Zebra"})),
          Type.boolean(false),
        );
      });

      // JavaScript's < puts a character above U+FFFF before U+E000 to U+FFFF, the server after.
      it("compares a character above U+FFFF after one from U+E000 to U+FFFF", () => {
        const rules = [rule({predicates: [["title", ">", "\uFFFD"]]})];

        assert.deepStrictEqual(
          reads(rules, document({title: "😀"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({title: "\uFFFD"})),
          Type.boolean(false),
        );
      });

      // A rule and the filter mirroring it have to admit the same rows, so a search matches here
      // the way a query matches it.
      it("matches a loose search ignoring case and accents", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", "starts_with", "jose"]]})],
            document({title: "José"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", "contains", "STRASSE"]]})],
            document({title: "Straße"}),
          ),
          Type.boolean(true),
        );
      });

      it("matches an exact search byte for byte", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", "starts_with_exact", "Jo"]]})],
            document({title: "José"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", "contains_exact", "jose"]]})],
            document({title: "José"}),
          ),
          Type.boolean(false),
        );
      });

      it("matches a search for another attribute's value", () => {
        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["summary", "contains", {attribute: "title"}]],
              }),
            ],
            document({summary: "Hi, I'm ADA", title: "ada"}),
          ),
          Type.boolean(true),
        );
      });

      it("never matches a search for another attribute when either is missing", () => {
        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["summary", "contains", {attribute: "title"}]],
              }),
            ],
            document({summary: "Hi, I'm Ada", title: null}),
          ),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [
                  ["summary", "starts_with_exact", {attribute: "title"}],
                ],
              }),
            ],
            document({summary: null, title: "ada"}),
          ),
          Type.boolean(false),
        );
      });

      it("passes over a missing value in a search", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", "contains", ""]]})],
            document({title: null}),
          ),
          Type.boolean(false),
        );
      });

      // The key folds case and diacritics, and `==` must not: what a bound reaches and what a
      // value equals are two different questions.
      it("keeps string equality exact", () => {
        const rules = [rule({predicates: [["title", "==", "Zebra"]]})];

        assert.deepStrictEqual(
          reads(rules, document({title: "Zebra"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({title: "zebra"})),
          Type.boolean(false),
        );
      });

      it("never matches an enum comparison against an unset value", () => {
        assert.deepStrictEqual(
          reads([rule({predicates: [["status", ">=", "draft"]]})], document()),
          Type.boolean(false),
        );
      });

      // Unequal values as well as equal ones: an operand never read would compare as a tie.
      it("compares two attributes of the row", () => {
        const entity = document({count: 3, priority: 3});
        const below = document({count: 3, priority: 5});

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<", {attribute: "priority"}]]})],
            below,
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", ">", {attribute: "priority"}]]})],
            below,
          ),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", ">=", {attribute: "priority"}]]})],
            entity,
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<=", {attribute: "priority"}]]})],
            entity,
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", ">", {attribute: "priority"}]]})],
            entity,
          ),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<", {attribute: "priority"}]]})],
            entity,
          ),
          Type.boolean(false),
        );
      });

      it("evaluates an attribute equality with nil as a regular value", () => {
        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["released_on", "==", {attribute: "due_on"}]],
              }),
            ],
            document(),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [["released_on", "!=", {attribute: "due_on"}]],
              }),
            ],
            document({released_on: "2026-03-01"}),
          ),
          Type.boolean(true),
        );
      });

      // A missing value reads as 0 here and sorts after a number on the server, so each tier would
      // let one pair of these through if it compared the missing value at all.
      it("never matches an ordering comparison between attributes when either is missing", () => {
        const entity = document({count: 3});

        for (const predicate of [
          ["count", "<=", {attribute: "priority"}],
          ["priority", ">=", {attribute: "count"}],
          ["count", ">=", {attribute: "priority"}],
          ["priority", "<=", {attribute: "count"}],
        ]) {
          assert.deepStrictEqual(
            reads([rule({predicates: [predicate]})], entity),
            Type.boolean(false),
          );
        }
      });

      // Zebra sorts after apple by its key and before it by its bytes. Mango and mango share a key,
      // so the values settle it.
      it("compares two string attributes by their sort keys", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", ">", {attribute: "summary"}]]})],
            document({summary: "apple", title: "Zebra"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", "<", {attribute: "summary"}]]})],
            document({summary: "mango", title: "Mango"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["title", ">", {attribute: "summary"}]]})],
            document({summary: "mango", title: "Mango"}),
          ),
          Type.boolean(false),
        );
      });

      // "published" is after "review" in the declared list and before it as a string.
      it("compares two enum attributes by their declared position", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["status", ">", {attribute: "stage"}]]})],
            document({stage: "review", status: "published"}),
          ),
          Type.boolean(true),
        );
      });

      it("compares an integer attribute with a float attribute", () => {
        const entity = document({count: 2, rating: 2.0});

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<", {attribute: "rating"}]]})],
            document({count: 2, rating: 2.5}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "==", {attribute: "rating"}]]})],
            entity,
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<=", {attribute: "rating"}]]})],
            entity,
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<", {attribute: "rating"}]]})],
            entity,
          ),
          Type.boolean(false),
        );
      });

      it("reads a path's attribute off the row its relationships lead to", () => {
        const rules = [
          rule({predicates: [[["folder", "parent", "archived"], "==", false]]}),
        ];

        LocalDatabase.putRow(FOLDER, {
          archived: true,
          id: FOLDER_ID,
          parent_id: PARENT_ID,
        });

        LocalDatabase.putRow(FOLDER, {archived: false, id: PARENT_ID});

        assert.deepStrictEqual(
          reads(rules, document({folder_id: FOLDER_ID})),
          Type.boolean(true),
        );

        LocalDatabase.putRow(FOLDER, {archived: true, id: PARENT_ID});

        assert.deepStrictEqual(
          reads(rules, document({folder_id: FOLDER_ID})),
          Type.boolean(false),
        );
      });

      // The relationships lead nowhere, so the path reads nil, which compares the way a missing
      // attribute does.
      it("reads a path that ends nowhere as nil", () => {
        const path = ["folder", "parent", "archived"];
        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          parent_id: null,
        });

        assert.deepStrictEqual(
          reads([rule({predicates: [[path, "==", false]]})], entity),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [[path, "!=", true]]})], entity),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [[path, "==", null]]})], entity),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [[["folder", "parent", "kind"], ">=", "low"]]})],
            entity,
          ),
          Type.boolean(false),
        );
      });

      // High sorts before medium as a string and after it in the declared list.
      it("compares a path's enum by the declared position of the attribute it ends at", () => {
        const rules = [
          rule({predicates: [[["folder", "kind"], ">", "medium"]]}),
        ];
        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, kind: "high"});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, kind: "low"});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));
      });

      it("compares a path's string by its sort key", () => {
        const rules = [rule({predicates: [[["folder", "name"], ">=", "m"]]})];
        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Mango"});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Łódź"});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));
      });

      it("compares an attribute with a path operand", () => {
        const rules = [
          rule({
            predicates: [["title", "==", {attribute: ["folder", "name"]}]],
          }),
        ];

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Plans"});

        assert.deepStrictEqual(
          reads(rules, document({folder_id: FOLDER_ID, title: "Plans"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({folder_id: FOLDER_ID, title: "Notes"})),
          Type.boolean(false),
        );
      });

      it("substitutes the actor in predicate values", () => {
        const rules = [
          rule({predicates: [["author_id", "==", {actor: true}]]}),
        ];
        const entity = document({author_id: ALICE});

        assert.deepStrictEqual(
          reads(rules, entity, Type.bitstring(ALICE)),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, entity, Type.bitstring(BOB)),
          Type.boolean(false),
        );
      });

      // The actor of a visitor is nobody rather than null - null would let a row whose reference is
      // missing match everyone.
      it("denies a rule referencing the actor to an anonymous session", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["author_id", "==", {actor: true}]]})],
            document({author_id: null}),
          ),
          Type.boolean(false),
        );
      });

      it("denies a rule with grant references to an anonymous session", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "owner"}),
        );

        assert.deepStrictEqual(
          reads([rule({to: [["own", ["owner"]]]})], document()),
          Type.boolean(false),
        );
      });

      // The actor of a visitor is nobody, never null - null would equal the missing author and hand
      // the visitor every authorless row through the first alternative.
      it("passes a visitor to the alternative that names nobody", () => {
        const rules = [
          rule({
            predicates: [
              {
                or: [
                  [["author_id", "==", {actor: true}]],
                  [["public", "==", true]],
                ],
              },
            ],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document({author_id: null, public: true})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({author_id: null, public: false})),
          Type.boolean(false),
        );
      });

      it("denies a visitor every alternative naming them", () => {
        const rules = [
          rule({
            predicates: [
              {
                or: [
                  [["author_id", "==", {actor: true}]],
                  [["author_id", "!=", {actor: true}]],
                ],
              },
            ],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document({author_id: null})),
          Type.boolean(false),
        );
      });

      it("denies a visitor a conjunction naming them beside a disjunction", () => {
        const rules = [
          rule({
            predicates: [
              ["author_id", "!=", {actor: true}],
              {or: [[["public", "==", true]], [["priority", ">=", 3]]]},
            ],
          }),
        ];

        const entity = document({author_id: null, public: true});

        assert.deepStrictEqual(
          reads(rules, entity, Type.bitstring(ALICE)),
          Type.boolean(true),
        );

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));
      });

      it("grants logged_in() to a user and denies it to a visitor", () => {
        const rules = [rule({predicates: [{loggedIn: true}]})];

        assert.deepStrictEqual(
          reads(rules, document(), Type.bitstring(ALICE)),
          Type.boolean(true),
        );

        assert.deepStrictEqual(reads(rules, document()), Type.boolean(false));
      });

      // The rule is asked for the given user, not the session's.
      it("grants logged_in() asked about another user", () => {
        LocalDatabase.actorKey = ALICE;
        LocalDatabase.actorEntityId = ALICE;

        try {
          assert.deepStrictEqual(
            reads(
              [rule({predicates: [{loggedIn: true}]})],
              document(),
              Type.bitstring(BOB),
            ),
            Type.boolean(true),
          );
        } finally {
          LocalDatabase.actorKey = null;
          LocalDatabase.actorEntityId = null;
        }
      });

      it("passes a visitor to the alternative beside logged_in()", () => {
        const rules = [
          rule({
            predicates: [{or: [[["public", "==", true]], [{loggedIn: true}]]}],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document({public: true})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({public: false})),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(rules, document({public: false}), Type.bitstring(ALICE)),
          Type.boolean(true),
        );
      });

      it("grants when one of the rule's grant references is held", () => {
        const rules = [
          rule({
            to: [
              ["own", ["owner"]],
              ["type", DOCUMENT, ["admin"]],
            ],
          }),
        ];

        assert.deepStrictEqual(
          reads(rules, document(), Type.bitstring(ALICE)),
          Type.boolean(false),
        );

        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: null,
            entity_type: DOCUMENT,
            role: "admin",
          }),
        );

        assert.deepStrictEqual(
          reads(rules, document(), Type.bitstring(ALICE)),
          Type.boolean(true),
        );
      });

      it("requires the predicates to hold alongside the grant references", () => {
        const rules = [
          rule({predicates: [["priority", ">=", 3]], to: [["own", ["owner"]]]}),
        ];

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "owner"}),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 3}), Type.bitstring(ALICE)),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(rules, document({priority: 1}), Type.bitstring(ALICE)),
          Type.boolean(false),
        );
      });

      it("delegates for a via requirement", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(true),
        );

        LocalDatabase.putRow(FOLDER, {archived: true, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(false),
        );
      });

      // A delegating rule is still evaluated for a visitor, because the type it delegates to skips
      // its own actor-referencing rules in turn.
      it("evaluates a delegating rule for an anonymous session", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule()]},
        );

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(true),
        );
      });
    });

    // What the reference has no counterpart for: it takes plain structs and an injected checker,
    // where this takes boxed terms and reads rows the client may or may not hold.
    describe("grant references over pot rows", () => {
      it("grants through a role held on the entity itself", () => {
        defineModel({read: [rule({to: [["own", ["viewer"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(true),
        );
      });

      // An own-scope role is held on the entity OR on its whole type, which the store spells as a
      // grant naming no resource.
      it("grants through a role held on the entity's whole type", () => {
        defineModel({read: [rule({to: [["own", ["viewer"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: null, entity_type: DOCUMENT}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(true),
        );
      });

      it("denies when the role is held by another user", () => {
        defineModel({read: [rule({to: [["own", ["viewer"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, user_id: BOB}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(false),
        );
      });

      it("denies when the role is held on another entity", () => {
        defineModel({read: [rule({to: [["own", ["viewer"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: FOLDER_ID, entity_type: DOCUMENT}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(false),
        );
      });

      // Ids are unique across types in practice but not by rule - what a grant is held ON is the
      // pair of type and id, so the type has to match too.
      it("denies when the role is held on another type's entity of the same id", () => {
        defineModel({read: [rule({to: [["own", ["viewer"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: FOLDER}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(false),
        );
      });

      it("denies when the held role is not one the rule names", () => {
        defineModel({read: [rule({to: [["own", ["owner"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: DOC,
            entity_type: DOCUMENT,
            role: "viewer",
          }),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(false),
        );
      });

      it("grants through a role held on a whole other type", () => {
        defineModel({read: [rule({to: [["type", FOLDER, ["admin"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: null, entity_type: FOLDER, role: "admin"}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(true),
        );
      });

      it("grants through a global role", () => {
        defineModel({read: [rule({to: [["global", ["MyApp.Roles.Admin"]]]})]});

        LocalDatabase.putRow(GRANT, grantRow({role: "MyApp.Roles.Admin"}));

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(true),
        );
      });

      it("grants through a role held on a related entity", () => {
        defineModel({
          read: [rule({to: [["rel", ["folder"], FOLDER, ["admin"]]]})],
        });

        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: FOLDER_ID,
            entity_type: FOLDER,
            role: "admin",
          }),
        );

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(true),
        );
      });

      it("denies a related-entity role when the relationship is unset", () => {
        defineModel({
          read: [rule({to: [["rel", ["folder"], FOLDER, ["admin"]]]})],
        });

        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: FOLDER_ID,
            entity_type: FOLDER,
            role: "admin",
          }),
        );

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: null}),
          ),
          Type.boolean(false),
        );
      });

      it("grants through a role held two hops away", () => {
        defineModel({
          read: [
            rule({to: [["rel", ["folder", "parent"], FOLDER, ["admin"]]]}),
          ],
        });

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: PARENT_ID});

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: PARENT_ID, entity_type: FOLDER, role: "admin"}),
        );

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(true),
        );
      });

      it("denies when a hop of the reference path is missing from the database", () => {
        defineModel({
          read: [
            rule({to: [["rel", ["folder", "parent"], FOLDER, ["admin"]]]}),
          ],
        });

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: PARENT_ID, entity_type: FOLDER, role: "admin"}),
        );

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(false),
        );
      });

      it("grants when any one of several references is held", () => {
        defineModel({
          read: [
            rule({
              to: [
                ["own", ["owner"]],
                ["type", FOLDER, ["admin"]],
              ],
            }),
          ],
        });

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: null, entity_type: FOLDER, role: "admin"}),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), document()),
          Type.boolean(true),
        );
      });

      // Every predicate must hold AND a reference must be held - the two are conjunction, not
      // alternatives.
      it("denies when the reference is held but a predicate fails", () => {
        defineModel({
          read: [
            rule({
              predicates: [["public", "==", true]],
              to: [["own", ["viewer"]]],
            }),
          ],
        });

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT}),
        );

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({public: false}),
          ),
          Type.boolean(false),
        );
      });

      describe("the grant store's own rule", () => {
        const grantOf = (entityId) =>
          Model.box(GRANT, {
            entity_id: entityId,
            entity_type: DOCUMENT,
            id: "grant-of-bob",
            role: "editor",
            user_id: BOB,
          });

        beforeEach(() => {
          defineModel();

          globalThis.Hologram.sync.model[GRANT].policy = {
            read: [rule({to: [["named", DOCUMENT, ["viewer"]]]})],
          };

          Model.reset();
        });

        it("grants through a role on the named entity or its whole type, not on a type-wide row", () => {
          LocalDatabase.putRow(
            GRANT,
            grantRow({entity_id: DOC, entity_type: DOCUMENT}),
          );

          LocalDatabase.putRow(
            GRANT,
            grantRow({entity_id: null, entity_type: DOCUMENT, user_id: BOB}),
          );

          assert.deepStrictEqual(
            can(Type.bitstring(ALICE), Type.atom("read"), grantOf(DOC)),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            can(Type.bitstring(BOB), Type.atom("read"), grantOf(DOC)),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            can(Type.bitstring(BOB), Type.atom("read"), grantOf(null)),
            Type.boolean(false),
          );
        });
      });
    });

    describe("delegation", () => {
      it("grants when the related entity's own rules grant the operation", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(true),
        );
      });

      it("denies when the related entity's own rules deny the operation", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        LocalDatabase.putRow(FOLDER, {archived: true, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(false),
        );
      });

      // A client holds neither the row nor the rules of a type its build never syncs, and cannot
      // ask the server mid-render - so the answer is no, as it is for any rule the rows do not
      // satisfy.
      it("denies when the related row is not in the database", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(false),
        );
      });

      it("denies when the relationship is unset", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: null})),
          Type.boolean(false),
        );
      });

      it("delegates through a path", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder", "parent"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {
          archived: true,
          id: FOLDER_ID,
          parent_id: PARENT_ID,
        });

        LocalDatabase.putRow(FOLDER, {archived: false, id: PARENT_ID});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), entity),
          Type.boolean(true),
        );

        LocalDatabase.putRow(FOLDER, {archived: true, id: PARENT_ID});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), entity),
          Type.boolean(false),
        );
      });

      it("denies when a hop of the delegation path is missing from the database", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder", "parent"]]})]},
          {read: [rule({predicates: [["archived", "==", false]]})]},
        );

        LocalDatabase.putRow(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          parent_id: PARENT_ID,
        });

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(false),
        );
      });
    });

    // Cases this side alone has: the server reads the rows along a path as stored, and a client
    // reads them from what it holds.
    describe("paths over pot rows", () => {
      const reads = (rules, entity) => {
        defineModel({read: rules});

        return can(Type.nil(), Type.atom("read"), entity);
      };

      // The server reads the row as stored, so the client cannot tell what it holds - taking it for a
      // missing row would grant `!= true` where the server may refuse. Nothing is granted on it.
      it("grants nothing on a path through a row the database does not hold", () => {
        const path = ["folder", "parent", "archived"];
        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: PARENT_ID});

        assert.deepStrictEqual(
          reads([rule({predicates: [[path, "!=", true]]})], entity),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [[path, "==", false]]})], entity),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads([rule({predicates: [[path, "==", null]]})], entity),
          Type.boolean(false),
        );
      });

      it("grants nothing on an attribute operand read through a row the database does not hold", () => {
        const predicates = [["title", "!=", {attribute: ["folder", "name"]}]];

        assert.deepStrictEqual(
          reads(
            [rule({predicates})],
            document({folder_id: FOLDER_ID, title: "draft"}),
          ),
          Type.boolean(false),
        );
      });

      it("grants nothing on a derived field reading a row the database does not hold", () => {
        const rules = [rule({predicates: [["folder_hidden", "==", false]]})];
        const entity = document({folder_id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));
      });

      // An empty reference reads nil inside a definition as it does in a rule, so the folder is not
      // archived when there is no folder.
      it("reads an empty reference inside a derived field's definition as nil", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["folder_hidden", "==", false]]})],
            document(),
          ),
          Type.boolean(true),
        );
      });

      it("grants nothing on a derived field reading another that reads a row the database does not hold", () => {
        const rules = [rule({predicates: [["visible", "==", true]]})];
        const entity = document({folder_id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));
      });

      it("takes the branch a derived if's condition decides, whatever the other branch reads", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["pick", "==", "a"]]})],
            document({folder_id: FOLDER_ID, title: "public"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["pick", "!=", "a"]]})],
            document({folder_id: FOLDER_ID, title: "draft"}),
          ),
          Type.boolean(false),
        );
      });

      it("grants nothing on a derived if whose condition reads a row the database does not hold", () => {
        const rules = [rule({predicates: [["folder_pick", "==", "open"]]})];
        const entity = document({folder_id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));
      });

      it("answers a derived condition's alternative that holds beside one reading a row the database does not hold", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["either", "==", true]]})],
            document({folder_id: FOLDER_ID, title: "public"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["either", "==", false]]})],
            document({folder_id: FOLDER_ID, title: "draft"}),
          ),
          Type.boolean(false),
        );
      });

      it("grants nothing on a derived concatenation reading a row the database does not hold", () => {
        const entity = document({folder_id: FOLDER_ID});

        assert.deepStrictEqual(
          reads([rule({predicates: [["folder_label", "!=", "x!"]]})], entity),
          Type.boolean(false),
        );

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Plans"});

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["folder_label", "==", "Plans!"]]})],
            entity,
          ),
          Type.boolean(true),
        );
      });

      it("grants nothing on a derived condition's attribute operand read through a row the database does not hold", () => {
        const rules = [
          rule({predicates: [["named_like_folder", "==", false]]}),
        ];
        const entity = document({folder_id: FOLDER_ID, title: "draft"});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(false));

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Plans"});

        assert.deepStrictEqual(reads(rules, entity), Type.boolean(true));
      });

      it("grants through an alternative that holds beside one reading a row the database does not hold", () => {
        const predicates = [
          {
            or: [
              [[["folder", "archived"], "!=", true]],
              [["title", "==", "public"]],
            ],
          },
        ];

        assert.deepStrictEqual(
          reads(
            [rule({predicates})],
            document({folder_id: FOLDER_ID, title: "public"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates})],
            document({folder_id: FOLDER_ID, title: "draft"}),
          ),
          Type.boolean(false),
        );
      });

      it("grants nothing on a conjunction one side of which reads a row the database does not hold", () => {
        const predicates = [
          [["folder", "archived"], "!=", true],
          ["title", "==", "public"],
        ];

        assert.deepStrictEqual(
          reads(
            [rule({predicates})],
            document({folder_id: FOLDER_ID, title: "public"}),
          ),
          Type.boolean(false),
        );
      });
    });

    // The client holds some of a set's rows, never knowingly all of them, so a held row decides only
    // what one row can - and nothing else grants.
    describe("quantifiers over pot rows", () => {
      const folder = (overrides = {}) =>
        Model.box(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          kind: null,
          name: null,
          parent_id: null,
          ...overrides,
        });

      const tag = () => Model.box(TAG, {id: TAG_ID, name: "urgent"});

      const folderReads = (predicates, userOrId = Type.nil()) => {
        defineModel({}, {read: [rule({predicates})]});

        return can(userOrId, Type.atom("read"), folder());
      };

      const putDocument = (overrides) =>
        LocalDatabase.putRow(DOCUMENT, {
          author_id: null,
          folder_id: FOLDER_ID,
          id: DOC,
          public: false,
          title: null,
          ...overrides,
        });

      const authoredByActor = {
        filter: [["author_id", "==", {actor: true}]],
        quantifier: "any",
        source: ["documents"],
      };

      it("grants an any once a held row of the set matches", () => {
        putDocument({author_id: ALICE});

        assert.deepStrictEqual(
          folderReads([authoredByActor], Type.bitstring(ALICE)),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          folderReads([authoredByActor], Type.bitstring(BOB)),
          Type.boolean(false),
        );
      });

      // Nobody wrote any document, whatever rows the client holds.
      it("grants a visitor nothing on an any naming the actor", () => {
        putDocument({author_id: null});

        assert.deepStrictEqual(
          folderReads([authoredByActor]),
          Type.boolean(false),
        );
      });

      it("grants nothing on a none, with a held matching row or without one", () => {
        const none = {...authoredByActor, quantifier: "none"};

        putDocument({author_id: ALICE});

        assert.deepStrictEqual(
          folderReads([none], Type.bitstring(ALICE)),
          Type.boolean(false),
        );
        assert.deepStrictEqual(
          folderReads([none], Type.bitstring(BOB)),
          Type.boolean(false),
        );
      });

      it("grants nothing on an all, with a held failing row or without one", () => {
        const all = {
          filter: [["public", "==", true]],
          quantifier: "all",
          source: ["documents"],
        };

        putDocument({public: false});

        assert.deepStrictEqual(folderReads([all]), Type.boolean(false));

        putDocument({public: true});

        assert.deepStrictEqual(folderReads([all]), Type.boolean(false));
      });

      // logged_in() is false for every document a visitor's none asks about, but the none names the
      // actor, so it grants a visitor nothing.
      it("grants a visitor nothing on a none holding logged_in()", () => {
        const none = {
          filter: [{loggedIn: true}],
          quantifier: "none",
          source: ["documents"],
        };

        putDocument({});

        assert.deepStrictEqual(folderReads([none]), Type.boolean(false));

        assert.deepStrictEqual(
          folderReads([none], Type.bitstring(ALICE)),
          Type.boolean(false),
        );
      });

      // The none grants nothing, so the alternative decides.
      it("grants a rule holding a none or an all through an alternative that holds", () => {
        const none = {...authoredByActor, quantifier: "none"};
        const predicates = [{or: [[none], [["name", "==", "open"]]]}];

        putDocument({author_id: ALICE});
        defineModel({}, {read: [rule({predicates})]});

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), folder({name: "open"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("read"), folder({name: "shut"})),
          Type.boolean(false),
        );
      });

      it("reads a path off a held row of the set", () => {
        const predicates = [
          {
            filter: [[["folder", "archived"], "==", false]],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        putDocument({});
        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(true));
      });

      it("compares a held row of the set with the row the quantifier is about", () => {
        const predicates = [
          {
            filter: [["title", "==", {attribute: {name: "name", outer: 1}}]],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        putDocument({title: "Plans"});
        defineModel({}, {read: [rule({predicates})]});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), folder({name: "Plans"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), folder({name: "Notes"})),
          Type.boolean(false),
        );
      });

      // The inner set is the folder's own, read on the row one quantifier out - so the rule asks
      // whether some document has another one beside it.
      it("reads a nested quantifier's set on a row above", () => {
        const predicates = [
          {
            filter: [
              {
                filter: [["id", "!=", {attribute: {name: "id", outer: 1}}]],
                quantifier: "any",
                source: {name: ["documents"], outer: 1},
              },
            ],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        putDocument({});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(false));

        putDocument({id: OTHER_DOC});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(true));
      });

      it("reads a set through a relationship", () => {
        const predicates = [
          {
            filter: [["public", "==", true]],
            quantifier: "any",
            source: ["folder", "documents"],
          },
        ];

        defineModel({read: [rule({predicates})]});
        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID});
        putDocument({id: OTHER_DOC, public: true});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(true),
        );
      });

      it("grants nothing on a set through a relationship to a row the database does not hold", () => {
        const predicates = [
          {
            filter: [["public", "==", true]],
            quantifier: "any",
            source: ["folder", "documents"],
          },
        ];

        defineModel({read: [rule({predicates})]});
        putDocument({id: OTHER_DOC, public: true});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(false),
        );
      });

      it("reads a set through two sets, each row once", () => {
        const predicates = [
          {
            filter: [["name", "==", "urgent"]],
            quantifier: "any",
            source: ["documents", "tags"],
          },
        ];

        putDocument({});
        LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(false));

        LocalDatabase.replaceFacts(DOCUMENT, "tags", DOC, [TAG_ID]);

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(true));
      });

      // The baked inverses are a plain object, so an inverse named like one of Object.prototype's
      // properties is followed to its rows rather than read as the property.
      it("reads a set through an inverse named like a prototype property", () => {
        const predicates = [
          {
            filter: [["name", "==", "urgent"]],
            quantifier: "any",
            source: ["toString", "tags"],
          },
        ];

        defineModel({}, {read: [rule({predicates})]});

        const inverses = globalThis.Hologram.sync.model[FOLDER].inverses;
        inverses.toString = inverses.documents;
        delete inverses.documents;
        Model.reset();

        putDocument({});
        LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});
        LocalDatabase.replaceFacts(DOCUMENT, "tags", DOC, [TAG_ID]);

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), folder()),
          Type.boolean(true),
        );
      });

      // A row not created yet has nothing in any set of its, as the server reads it - not every held
      // row whose reference is empty too.
      it("reads no set off a row with no id", () => {
        const predicates = [
          {
            filter: [["public", "==", true]],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        putDocument({folder_id: null, public: true});
        defineModel({}, {read: [rule({predicates})]});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), folder({id: null})),
          Type.boolean(false),
        );
      });

      it("reads a to-many's set through its held pairs", () => {
        const predicates = [
          {
            filter: [["name", "==", "urgent"]],
            quantifier: "any",
            source: ["tags"],
          },
        ];

        defineModel({read: [rule({predicates})]});
        LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document()),
          Type.boolean(false),
        );

        LocalDatabase.replaceFacts(DOCUMENT, "tags", DOC, [TAG_ID]);

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document()),
          Type.boolean(true),
        );
      });

      // A client files the pairs of an inverse of a to-many under the row it reverses them for.
      it("reads an inverse of a to-many's set through the pairs filed for it", () => {
        const predicates = [
          {
            filter: [["title", "==", "Plans"]],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        defineModel({}, {}, {}, {read: [rule({predicates})]});
        putDocument({title: "Plans"});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), tag()),
          Type.boolean(false),
        );

        LocalDatabase.replaceFacts(TAG, "documents", TAG_ID, [DOC]);

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), tag()),
          Type.boolean(true),
        );
      });
    });

    // A deploy can repoint an inverse the rules read. A tab opened before it keeps its own, with the
    // sets filed under it, while the rules it's handed go by the new one.
    describe("quantifiers over an inverse the rules handed over redefine", () => {
      const plans = (quantifier, source) => ({
        filter: [["title", "==", "Plans"]],
        quantifier,
        source,
      });

      // Hands over the given rules, and the inverse of the given type they were written against.
      const handOver = (type, inverse, policies) => {
        defineModel();

        const model = globalThis.Hologram.sync.model;

        model[DOCUMENT].relationships.old_folder = {
          toMany: false,
          type: FOLDER,
        };
        model[DOCUMENT].relationships.old_tags = {toMany: true, type: TAG};
        model[FOLDER].relationships.tags = {toMany: true, type: TAG};
        Object.assign(model[DOCUMENT], {constraints: {}, defaults: {}});

        const entries = Object.fromEntries(
          Object.entries(policies).map(([policyType, policy]) => [
            policyType,
            {derived: {}, inverses: {}, operations: ["read"], policy},
          ]),
        );

        entries[type] ??= {
          derived: {},
          inverses: {},
          operations: [],
          policy: {},
        };
        entries[type].inverses = {documents: {toMany: true, ...inverse}};

        Model.replaceRules(entries);
      };

      const oldTags = {forward: "old_tags", reference: false, type: DOCUMENT};

      // The sets a test files are of relationships only this model has.
      beforeEach(() => {
        handOver(TAG, oldTags, {});
      });

      afterEach(() => {
        LocalDatabase.actorEntityId = null;
      });

      const putDocument = (id, title, facts = {}, overrides = {}) => {
        LocalDatabase.putRow(DOCUMENT, {id, title, ...overrides});

        for (const [name, targetIds] of Object.entries(facts)) {
          LocalDatabase.replaceFacts(DOCUMENT, name, id, targetIds);
        }
      };

      const reads = (entity) => can(Type.nil(), Type.atom("read"), entity);
      const tag = () => Model.box(TAG, {id: TAG_ID, name: "urgent"});

      const tagReads = (predicate) => {
        handOver(TAG, oldTags, {
          [TAG]: {read: [rule({predicates: [predicate]})]},
        });

        return reads(tag());
      };

      it("grants an any by a row the redefined inverse holds", () => {
        putDocument(DOC, "Plans", {old_tags: [TAG_ID]});

        assert.deepStrictEqual(
          tagReads(plans("any", ["documents"])),
          Type.boolean(true),
        );
      });

      it("grants nothing on an any by a row the tab's own inverse alone holds", () => {
        putDocument(DOC, "Plans", {tags: [TAG_ID]});
        LocalDatabase.replaceFacts(TAG, "documents", TAG_ID, [DOC]);

        assert.deepStrictEqual(
          tagReads(plans("any", ["documents"])),
          Type.boolean(false),
        );
      });

      it("reads a redefined inverse of a to-one", () => {
        const inverse = {
          forward: "old_folder",
          reference: true,
          type: DOCUMENT,
        };
        const predicates = [plans("any", ["documents"])];
        const folder = () =>
          Model.box(FOLDER, {id: FOLDER_ID, parent_id: null});

        handOver(FOLDER, inverse, {[FOLDER]: {read: [rule({predicates})]}});

        putDocument(DOC, "Plans", {}, {folder_id: FOLDER_ID});
        assert.deepStrictEqual(reads(folder()), Type.boolean(false));

        putDocument(DOC, "Plans", {}, {old_folder_id: FOLDER_ID});
        assert.deepStrictEqual(reads(folder()), Type.boolean(true));
      });

      it("reads a redefined inverse after another hop", () => {
        const predicates = [plans("any", ["tags", "documents"])];

        handOver(TAG, oldTags, {[DOCUMENT]: {read: [rule({predicates})]}});

        LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});
        putDocument(DOC, "Notes", {tags: [TAG_ID]});
        putDocument(OTHER_DOC, "Plans", {old_tags: [TAG_ID]});

        assert.deepStrictEqual(reads(document()), Type.boolean(true));
      });

      it("reads the rows of the type a redefined inverse leads to", () => {
        const inverse = {forward: "tags", reference: false, type: FOLDER};

        const predicates = [
          {
            filter: [["name", "==", "Plans"]],
            quantifier: "any",
            source: ["documents", "parent"],
          },
        ];

        handOver(TAG, inverse, {[TAG]: {read: [rule({predicates})]}});

        LocalDatabase.putRow(FOLDER, {id: PARENT_ID, name: "Plans"});
        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: PARENT_ID});
        LocalDatabase.replaceFacts(FOLDER, "tags", FOLDER_ID, [TAG_ID]);

        assert.deepStrictEqual(reads(tag()), Type.boolean(true));
      });

      describe("with the server's verdict on the row", () => {
        const KEY = "read:00112233aabbccdd";

        const tagReadsByVerdict = (predicate) => {
          handOver(TAG, oldTags, {
            [TAG]: {read: [rule({predicates: [predicate]})]},
          });

          globalThis.Hologram.sync.model[TAG].verdicts = {
            read: {reads: [DOCUMENT], verdict: KEY},
          };

          Model.reset();

          LocalDatabase.actorEntityId = ALICE;
          LocalDatabase.putRow(TAG, {
            id: TAG_ID,
            name: "urgent",
            $verdicts: {[KEY]: true},
          });

          return can(Type.bitstring(ALICE), Type.atom("read"), tag());
        };

        it("answers a none a held row of the redefined inverse matches without it", () => {
          putDocument(DOC, "Plans", {old_tags: [TAG_ID]});

          assert.deepStrictEqual(
            tagReadsByVerdict(plans("none", ["documents"])),
            Type.boolean(false),
          );
        });

        it("answers by it when only the tab's own inverse holds a matching row", () => {
          putDocument(DOC, "Plans", {tags: [TAG_ID]});
          LocalDatabase.replaceFacts(TAG, "documents", TAG_ID, [DOC]);

          assert.deepStrictEqual(
            tagReadsByVerdict(plans("none", ["documents"])),
            Type.boolean(true),
          );
        });
      });

      it("answers no over the row after a change to the type a redefined inverse leads to", () => {
        const inverse = {forward: "tags", reference: false, type: FOLDER};

        const predicates = [
          {
            filter: [],
            quantifier: "any",
            source: {name: ["tags", "documents"], outer: 1},
          },
        ];

        const update = rule({new: {predicates}});

        const asks = () =>
          Elixir_Hologram_Auth["can?/4"](
            Type.nil(),
            Type.atom("update"),
            document(),
            Type.keywordList([[Type.atom("title"), Type.bitstring("x")]]),
          );

        LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});
        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: null});
        LocalDatabase.replaceFacts(DOCUMENT, "tags", DOC, [TAG_ID]);
        LocalDatabase.replaceFacts(FOLDER, "tags", FOLDER_ID, [TAG_ID]);

        const policies = {[DOCUMENT]: {"update:title": [update]}};

        // Of its own, the inverse leads to the changed type, which leaves the set open.
        handOver(TAG, inverse, policies);
        assert.deepStrictEqual(asks(), Type.boolean(true));

        handOver(TAG, oldTags, policies);
        LocalDatabase.replaceFacts(DOCUMENT, "old_tags", OTHER_DOC, [TAG_ID]);
        LocalDatabase.putRow(DOCUMENT, {id: OTHER_DOC, title: "x"});
        assert.deepStrictEqual(asks(), Type.boolean(false));
      });
    });

    // A deploy can define a derived field the rules read anew, and swap a name between a derived field
    // and an inverse. The tab keeps its own for its pages, while the rules it's handed go by the new
    // one.
    describe("derived fields the rules handed over redefine", () => {
      const scalar = (definition, overrides = {}) => ({
        definition,
        kind: "scalar",
        type: "string",
        values: null,
        ...overrides,
      });

      const suffixed = (name, suffix) =>
        scalar({concat: [{name}, {value: suffix}]});

      // Whether the entity can be read by a rule of the given predicates, handed over with the given
      // derived fields and inverses of each type.
      const reads = (entity, predicates, entries) => {
        const ruled = Type.atomToString(
          Type.mapGet(entity, Type.atom("__struct__")),
        ).replace("Elixir.", "");

        Model.replaceRules(
          Object.fromEntries(
            [DOCUMENT, FOLDER, TAG].map((type) => [
              type,
              {
                derived: {},
                inverses: {},
                operations: ["read"],
                policy: type === ruled ? {read: [rule({predicates})]} : {},
                ...entries[type],
              },
            ]),
          ),
        );

        return can(Type.nil(), Type.atom("read"), entity);
      };

      const tag = () => Model.box(TAG, {id: TAG_ID, name: "urgent"});

      it("reads the definition handed over", () => {
        const entries = {
          [DOCUMENT]: {derived: {label: suffixed("title", "?")}},
        };
        const entity = document({title: "Plans"});

        assert.deepStrictEqual(
          reads(entity, [["label", "==", "Plans?"]], entries),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          reads(entity, [["label", "==", "Plans!"]], entries),
          Type.boolean(false),
        );
      });

      it("reads a redefined definition through another redefined one", () => {
        const derived = {
          label: suffixed("title", "?"),
          shout: suffixed("label", "#"),
        };

        assert.deepStrictEqual(
          reads(document({title: "Plans"}), [["shout", "==", "Plans?#"]], {
            [DOCUMENT]: {derived},
          }),
          Type.boolean(true),
        );
      });

      it("reads a redefined definition on a row a path leads to", () => {
        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "Plans"});

        assert.deepStrictEqual(
          reads(
            document({folder_id: FOLDER_ID}),
            [[["folder", "shout"], "==", "Plans?"]],
            {[FOLDER]: {derived: {shout: suffixed("name", "?")}}},
          ),
          Type.boolean(true),
        );
      });

      it("reads a redefined definition on a row of a quantifier's set", () => {
        LocalDatabase.putRow(DOCUMENT, {
          folder_id: FOLDER_ID,
          id: DOC,
          title: "Plans",
        });

        const predicates = [
          {
            filter: [["label", "==", "Plans?"]],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        assert.deepStrictEqual(
          reads(Model.box(FOLDER, {id: FOLDER_ID}), predicates, {
            [DOCUMENT]: {derived: {label: suffixed("title", "?")}},
          }),
          Type.boolean(true),
        );
      });

      it("orders by the values a redefined enum declares", () => {
        const rank = scalar(
          {value: "high"},
          {type: "enum", values: ["low", "high"]},
        );

        assert.deepStrictEqual(
          reads(document(), [["rank", ">", "low"]], {
            [DOCUMENT]: {derived: {rank}},
          }),
          Type.boolean(true),
        );
      });

      // As the text the tab's own label holds, the later year would come first.
      it("orders by the type a redefined field declares", () => {
        const label = scalar({value: "10000-01-01"}, {type: "date"});

        assert.deepStrictEqual(
          reads(document(), [["label", ">", "9999-01-01"]], {
            [DOCUMENT]: {derived: {label}},
          }),
          Type.boolean(true),
        );
      });

      it("reads a derived field the tab holds an inverse in place of", () => {
        assert.deepStrictEqual(
          reads(tag(), [["documents", "==", "urgent!"]], {
            [TAG]: {derived: {documents: suffixed("name", "!")}},
          }),
          Type.boolean(true),
        );
      });

      // The held rows of a derived set decide nothing, whatever the tab's own inverse holds.
      it("grants nothing on a derived set the tab holds an inverse in place of", () => {
        LocalDatabase.putRow(DOCUMENT, {id: DOC, title: "Plans"});
        LocalDatabase.replaceFacts(TAG, "documents", TAG_ID, [DOC]);

        const query = {
          cardinality: "set",
          entity: DOCUMENT,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          source: {chain: ["other_documents"], owner: TAG},
          take: 2,
        };

        const documents = {definition: {query}, entity: DOCUMENT, kind: "set"};

        assert.deepStrictEqual(
          reads(
            tag(),
            [{filter: [], quantifier: "any", source: ["documents"]}],
            {
              [TAG]: {derived: {documents}},
            },
          ),
          Type.boolean(false),
        );
      });

      it("grants by a held row of an inverse the tab holds a derived field in place of", () => {
        const inverse = {
          forward: "folder",
          reference: true,
          toMany: true,
          type: DOCUMENT,
        };

        LocalDatabase.putRow(DOCUMENT, {
          folder_id: FOLDER_ID,
          id: DOC,
          title: "Plans",
        });

        assert.deepStrictEqual(
          reads(
            Model.box(FOLDER, {id: FOLDER_ID}),
            [
              {
                filter: [["title", "==", "Plans"]],
                quantifier: "any",
                source: ["recent_documents"],
              },
            ],
            {[FOLDER]: {inverses: {recent_documents: inverse}}},
          ),
          Type.boolean(true),
        );
      });

      it("reads the tab's own definition again once later rules bring it back", () => {
        const entity = document({title: "Plans"});
        const predicates = [["label", "==", "Plans!"]];

        assert.deepStrictEqual(
          reads(entity, predicates, {
            [DOCUMENT]: {derived: {label: suffixed("title", "?")}},
          }),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(entity, predicates, {
            [DOCUMENT]: {derived: {label: suffixed("title", "!")}},
          }),
          Type.boolean(true),
        );
      });
    });

    // Cases this side alone has: a none or an all the held rows leave open is answered by the
    // server's verdict, carried on the row's last frame, while nothing this client wrote since may
    // have moved it.
    describe("verdicts", () => {
      const KEY = "read:00112233aabbccdd";

      const folder = (overrides = {}) =>
        Model.box(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          kind: null,
          name: null,
          parent_id: null,
          ...overrides,
        });

      const putFolder = (verdicts) =>
        LocalDatabase.putRow(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          kind: null,
          name: null,
          parent_id: null,
          ...(verdicts === undefined ? {} : {$verdicts: verdicts}),
        });

      const putDocument = (overrides) =>
        LocalDatabase.putRow(DOCUMENT, {
          author_id: null,
          folder_id: FOLDER_ID,
          id: DOC,
          public: false,
          title: null,
          ...overrides,
        });

      // The verdict entries the build bakes for the given type's operations, beside its rules.
      const putVerdicts = (type, verdicts) => {
        globalThis.Hologram.sync.model[type].verdicts = verdicts;
      };

      const FOLDER_VERDICTS = {read: {reads: [DOCUMENT, FOLDER], verdict: KEY}};

      const noPublic = {
        filter: [["public", "==", true]],
        quantifier: "none",
        source: ["documents"],
      };

      const allPublic = {
        filter: [["public", "==", true]],
        quantifier: "all",
        source: ["documents"],
      };

      const folderReads = (
        predicates,
        userOrId = Type.nil(),
        entity = folder(),
      ) => {
        defineModel({}, {read: [rule({predicates})]});
        putVerdicts(FOLDER, FOLDER_VERDICTS);

        return can(userOrId, Type.atom("read"), entity);
      };

      it("keeps the verdict of a row holding a big integer", () => {
        LocalDatabase.putRow(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          kind: null,
          name: null,
          parent_id: null,
          size: 9007199254740993n,
          $verdicts: {[KEY]: true},
        });

        assert.deepStrictEqual(
          folderReads(
            [noPublic],
            Type.nil(),
            folder({size: 9007199254740993n}),
          ),
          Type.boolean(true),
        );
      });

      const pendingWrite = (type, id) => {
        const batch = Batches.open("verdicts");

        batch.append({
          entity_id: id,
          entity_type: type,
          new_data: {title: "Moved"},
          op: "update",
          stamp: 1,
        });

        return batch;
      };

      afterEach(() => {
        Batches.reset();
        LocalDatabase.actorKey = null;
        LocalDatabase.actorEntityId = null;
      });

      it("grants on a true verdict", () => {
        putFolder({[KEY]: true});

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(true));
      });

      it("grants nothing on a false verdict", () => {
        putFolder({[KEY]: false});

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      // A resync for other rules forgets them, since rules changed only where the browser can't see
      // keep their keys.
      it("grants nothing on a verdict held from before a resync for other rules", () => {
        putFolder({[KEY]: true});
        LocalDatabase.forgetVerdicts();

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      it("grants nothing on a row the server has not sent", () => {
        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      it("grants nothing on a row the server sent with no verdicts", () => {
        putFolder();

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      it("grants nothing on a verdict while a pending write names a type it reads", () => {
        putFolder({[KEY]: true});
        pendingWrite(DOCUMENT, OTHER_DOC);

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      // The frame of a landed write may be on its way, but the server has not said the batch stood.
      it("grants nothing on a verdict while a landed write the server has not answered names a type it reads", () => {
        putFolder({[KEY]: true});

        pendingWrite(DOCUMENT, OTHER_DOC).land(
          new Set([`${DOCUMENT} ${OTHER_DOC}`]),
        );

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      it("grants on a verdict while a pending write names only a type it does not read", () => {
        putFolder({[KEY]: true});
        pendingWrite(TAG, TAG_ID);

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(true));
      });

      it("grants on the session user's verdict asked about the session user", () => {
        LocalDatabase.actorKey = ALICE;
        LocalDatabase.actorEntityId = ALICE;
        putFolder({[KEY]: true});

        assert.deepStrictEqual(
          folderReads([noPublic], Type.bitstring(ALICE)),
          Type.boolean(true),
        );
      });

      // The server worked the verdict out for the session's user, and another user's documents may
      // be ones this client does not hold.
      it("grants nothing on the session user's verdict asked about another user", () => {
        LocalDatabase.actorKey = ALICE;
        LocalDatabase.actorEntityId = ALICE;
        putFolder({[KEY]: true});

        assert.deepStrictEqual(
          folderReads([noPublic], Type.bitstring(BOB)),
          Type.boolean(false),
        );
      });

      // The server works the verdicts of a session whose user id names no user entity out for a
      // visitor, so they answer a visitor's question.
      it("grants on the verdict of a session whose user id Hologram doesn't generate", () => {
        LocalDatabase.actorKey = "user_id_1";
        putFolder({[KEY]: true});

        assert.deepStrictEqual(
          folderReads([noPublic], Type.bitstring("user_id_1")),
          Type.boolean(true),
        );

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(true));
      });

      // The server reads a raw user id spelled as a canonical uuid - an atom on the server - as a
      // visitor when it is no user entity's id, and works the verdicts out for a visitor, so they
      // answer a visitor's question even though the raw id looks like an entity id.
      it("grants on the verdict of a session whose user id is no entity id however it is spelled", () => {
        LocalDatabase.actorKey = ALICE;
        LocalDatabase.actorEntityId = null;
        putFolder({[KEY]: true});

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(true));
      });

      it("grants nothing on the session user's verdict asked about a visitor", () => {
        LocalDatabase.actorKey = ALICE;
        LocalDatabase.actorEntityId = ALICE;
        putFolder({[KEY]: true});

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      // The server worked the verdict out over the row as stored, and a struct changed in an action
      // may name another set.
      it("grants nothing on a verdict asked about a struct whose stored fields differ from the row's", () => {
        putFolder({[KEY]: true});

        assert.deepStrictEqual(
          folderReads([noPublic], Type.nil(), folder({parent_id: PARENT_ID})),
          Type.boolean(false),
        );
      });

      // A server-only attribute reaches a struct as its sentinel and a base row as nothing at all, so
      // the folder's secret says nothing about whether the struct is the row the verdict is about.
      describe("on a type with a server-only attribute", () => {
        const secretFolderReads = (entity) => {
          defineModel({}, {read: [rule({predicates: [noPublic]})]});
          putVerdicts(FOLDER, FOLDER_VERDICTS);

          const folderEntry = globalThis.Hologram.sync.model[FOLDER];
          folderEntry.attributes.secret = "boolean";
          folderEntry.serverOnly = ["secret"];
          Model.reset();

          putFolder({[KEY]: true});

          return can(Type.nil(), Type.atom("read"), entity());
        };

        it("grants on a true verdict asked about a struct holding the sentinel", () => {
          assert.deepStrictEqual(
            secretFolderReads(() => folder()),
            Type.boolean(true),
          );
        });

        it("grants nothing on a verdict asked about a struct holding a value in its place", () => {
          const withSecret = () =>
            Type.mapPut(folder(), Type.atom("secret"), Type.boolean(true));

          assert.deepStrictEqual(
            secretFolderReads(withSecret),
            Type.boolean(false),
          );
        });
      });

      // A document that just landed beats a none the server answered before it.
      it("grants nothing on a true none verdict a held matching row refutes", () => {
        putFolder({[KEY]: true});
        putDocument({public: true});

        assert.deepStrictEqual(folderReads([noPublic]), Type.boolean(false));
      });

      it("grants nothing on a true all verdict a held failing row refutes", () => {
        putFolder({[KEY]: true});
        putDocument({public: false});

        assert.deepStrictEqual(folderReads([allPublic]), Type.boolean(false));
      });

      it("grants on a true all verdict every held row agrees with", () => {
        putFolder({[KEY]: true});
        putDocument({public: true});

        assert.deepStrictEqual(folderReads([allPublic]), Type.boolean(true));
      });

      it("answers a none over an any from a held row before the verdict", () => {
        const predicates = [
          {
            filter: [
              {
                filter: [["name", "==", "urgent"]],
                quantifier: "any",
                source: ["tags"],
              },
            ],
            quantifier: "none",
            source: ["documents"],
          },
        ];

        putFolder({[KEY]: true});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(true));

        putDocument({});
        LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});
        LocalDatabase.replaceFacts(DOCUMENT, "tags", DOC, [TAG_ID]);

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(false));
      });

      // A held row cannot show an inner none holds, so the verdict decides whatever is held.
      it("answers an any over a none from the verdict", () => {
        const predicates = [
          {
            filter: [
              {
                filter: [["name", "==", "urgent"]],
                quantifier: "none",
                source: ["tags"],
              },
            ],
            quantifier: "any",
            source: ["documents"],
          },
        ];

        putDocument({});
        putFolder({[KEY]: true});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(true));

        putFolder({[KEY]: false});

        assert.deepStrictEqual(folderReads(predicates), Type.boolean(false));
      });

      // The inner set is the folder's recent documents, read on the folder one quantifier out - and the
      // held document may be one the server's bound leaves out.
      const anyRecentPublic = {
        filter: [
          {
            filter: [["public", "==", true]],
            quantifier: "any",
            source: {name: ["recent_documents"], outer: 1},
          },
        ],
        quantifier: "any",
        source: ["documents"],
      };

      it("grants nothing on an any over a derived set inside another quantifier a held row matches", () => {
        putFolder();
        putDocument({public: true});

        assert.deepStrictEqual(
          folderReads([anyRecentPublic]),
          Type.boolean(false),
        );
      });

      it("grants on a true verdict on a quantifier holding an any over a derived set", () => {
        putFolder({[KEY]: true});
        putDocument({public: true});

        assert.deepStrictEqual(
          folderReads([anyRecentPublic]),
          Type.boolean(true),
        );
      });

      // A held public document may be one the server's bound leaves out, so it refutes nothing.
      it("grants on a true verdict on a none over a derived set a held row matches", () => {
        const recent = {
          filter: [["public", "==", true]],
          quantifier: "none",
          source: ["recent_documents"],
        };

        putFolder({[KEY]: true});
        putDocument({public: true});

        assert.deepStrictEqual(folderReads([recent]), Type.boolean(true));
      });

      it("reads the verdict on an any over a derived set past a relationship to its owner", () => {
        const recent = {
          filter: [["public", "==", true]],
          quantifier: "any",
          source: ["folder", "recent_documents"],
        };

        defineModel({read: [rule({predicates: [recent]})]});
        putVerdicts(DOCUMENT, {
          read: {reads: [DOCUMENT, FOLDER], verdict: KEY},
        });
        putFolder();
        putDocument({$verdicts: {[KEY]: true}});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: FOLDER_ID})),
          Type.boolean(true),
        );
      });

      it("grants on a true verdict on an any over a derived set", () => {
        const recent = {
          filter: [["public", "==", true]],
          quantifier: "any",
          source: ["recent_documents"],
        };

        putFolder({[KEY]: true});

        assert.deepStrictEqual(folderReads([recent]), Type.boolean(true));
      });

      it("grants nothing on a false verdict on an any over a derived set a held row matches", () => {
        const recent = {
          filter: [["public", "==", true]],
          quantifier: "any",
          source: ["recent_documents"],
        };

        putFolder({[KEY]: false});
        putDocument({public: true});

        assert.deepStrictEqual(folderReads([recent]), Type.boolean(false));
      });

      it("reads the verdict of the row a via: leads to", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [noPublic]})]},
        );

        putVerdicts(FOLDER, FOLDER_VERDICTS);

        const entity = document({folder_id: FOLDER_ID});

        putFolder({[KEY]: true});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), entity),
          Type.boolean(true),
        );

        putFolder({[KEY]: false});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), entity),
          Type.boolean(false),
        );
      });

      // In a read rule, a predicate reading a row of a type nobody may read is its triple: an empty
      // reference reads no row, so this client answers it itself, and the operation's verdict answers
      // it when the reference names a folder it doesn't hold.
      describe("on a predicate reading a type nobody may read", () => {
        const noFolderArchived = [["folder", "archived"], "==", null];

        const documentReads = (userId, entity) => {
          defineModel({read: [rule({predicates: [noFolderArchived]})]});
          putVerdicts(DOCUMENT, {read: {reads: [FOLDER], verdict: KEY}});

          return can(Type.bitstring(userId), Type.atom("read"), entity);
        };

        beforeEach(() => {
          LocalDatabase.actorKey = ALICE;
          LocalDatabase.actorEntityId = ALICE;
        });

        // The server worked the verdict out for the session's user only.
        it("answers itself for another user when the reference is empty", () => {
          putDocument({$verdicts: {[KEY]: true}, folder_id: null});

          assert.deepStrictEqual(
            documentReads(BOB, document({folder_id: null})),
            Type.boolean(true),
          );
        });

        // A struct changed in an action is not the row the verdict is about.
        it("answers itself for a changed struct when the reference is empty", () => {
          putDocument({$verdicts: {[KEY]: true}, folder_id: null});

          assert.deepStrictEqual(
            documentReads(ALICE, document({folder_id: null, title: "Renamed"})),
            Type.boolean(true),
          );
        });

        it("answers from the verdict when the reference names a folder it doesn't hold", () => {
          const folderReads = (verdict, userId) => {
            putDocument({$verdicts: {[KEY]: verdict}});

            return documentReads(userId, document({folder_id: FOLDER_ID}));
          };

          assert.deepStrictEqual(folderReads(true, ALICE), Type.boolean(true));
          assert.deepStrictEqual(
            folderReads(false, ALICE),
            Type.boolean(false),
          );
          assert.deepStrictEqual(folderReads(true, BOB), Type.boolean(false));
        });
      });

      // In a read rule, a delegation whose chain passes a row of a type nobody may read comes with a
      // third element, true, and is unknown: no client holds the folder it asks, so the operation's
      // verdict answers.
      describe("on a delegation through a type nobody may read", () => {
        const toFolder = ["read", ["folder"], true];

        const documentReads = (userId) => {
          defineModel({read: [rule({via: toFolder})]}, {read: [rule()]});
          putVerdicts(DOCUMENT, {read: {reads: [FOLDER], verdict: KEY}});

          return can(
            Type.bitstring(userId),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          );
        };

        beforeEach(() => {
          LocalDatabase.actorKey = ALICE;
          LocalDatabase.actorEntityId = ALICE;
        });

        it("grants on a true verdict", () => {
          putDocument({$verdicts: {[KEY]: true}});

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(true));
        });

        // The held folder would grant it, but the verdict alone answers.
        it("grants nothing on a false verdict", () => {
          putDocument({$verdicts: {[KEY]: false}});
          putFolder();

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(false));
        });

        // The held folder would grant it from here on, so the verdict path is what refuses.
        it("grants nothing on a verdict while a pending write names a type it reads", () => {
          putDocument({$verdicts: {[KEY]: true}});
          putFolder();
          pendingWrite(FOLDER, FOLDER_ID);

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(false));
        });

        it("grants nothing on the session user's verdict asked about another user", () => {
          putDocument({$verdicts: {[KEY]: true}});
          putFolder();

          assert.deepStrictEqual(documentReads(BOB), Type.boolean(false));
        });

        it("grants nothing on a row the server sent with no verdicts", () => {
          putDocument({});
          putFolder();

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(false));
        });

        // The delegation reads only the rows its chain leads to, and a changed struct is not the row.
        it("grants on a verdict while a pending write names another row of the rule's type", () => {
          putDocument({$verdicts: {[KEY]: true}});
          pendingWrite(DOCUMENT, OTHER_DOC);

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(true));
        });

        // A document's update rule asks its folder's read rule, whose delegation to the folder's
        // parent is answered from the folder row's verdict.
        it("answers a delegation to the read rule from the related row's verdict", () => {
          defineModel(
            {update: [rule({via: ["read", ["folder"]]})]},
            {read: [rule({via: ["read", ["parent"], true]})]},
          );

          putVerdicts(FOLDER, {read: {reads: [FOLDER], verdict: KEY}});

          const documentUpdate = () =>
            can(
              Type.bitstring(ALICE),
              Type.atom("update"),
              document({folder_id: FOLDER_ID}),
            );

          putFolder({[KEY]: true});

          assert.deepStrictEqual(documentUpdate(), Type.boolean(true));

          putFolder({[KEY]: false});

          assert.deepStrictEqual(documentUpdate(), Type.boolean(false));
        });
      });

      // In a read rule, a role reference reading a row of a type nobody may read comes with a fifth
      // element, true, and is unknown: no client holds the folder the parent's id is read off, so the
      // operation's verdict answers.
      describe("on a role reference through a type nobody may read", () => {
        const viaFolderParent = [
          "rel",
          ["folder", "parent"],
          FOLDER,
          ["admin"],
          true,
        ];

        const documentReads = (userId) => {
          defineModel({read: [rule({to: [viaFolderParent]})]});
          putVerdicts(DOCUMENT, {read: {reads: [FOLDER, GRANT], verdict: KEY}});

          return can(
            Type.bitstring(userId),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          );
        };

        beforeEach(() => {
          LocalDatabase.actorKey = ALICE;
          LocalDatabase.actorEntityId = ALICE;
        });

        it("grants on a true verdict", () => {
          putDocument({$verdicts: {[KEY]: true}});

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(true));
        });

        // The held rows would grant it, but the verdict alone answers.
        it("grants nothing on a false verdict", () => {
          putDocument({$verdicts: {[KEY]: false}});
          LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: PARENT_ID});

          LocalDatabase.putRow(
            GRANT,
            grantRow({
              entity_id: PARENT_ID,
              entity_type: FOLDER,
              role: "admin",
            }),
          );

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(false));
        });

        it("grants nothing on a verdict while a pending write names the grant store", () => {
          putDocument({$verdicts: {[KEY]: true}});
          pendingWrite(GRANT, TAG_ID);

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(false));
        });

        it("grants nothing on the session user's verdict asked about another user", () => {
          putDocument({$verdicts: {[KEY]: true}});

          assert.deepStrictEqual(documentReads(BOB), Type.boolean(false));
        });

        it("grants nothing on a row the server sent with no verdicts", () => {
          putDocument({});

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(false));
        });

        // A document's update rule asks its folder's read rule, whose reference reads the folder's
        // parent's parent, answered from the folder row's verdict.
        it("answers a delegation to the read rule from the related row's verdict", () => {
          defineModel(
            {update: [rule({via: ["read", ["folder"]]})]},
            {
              read: [
                rule({
                  to: [["rel", ["parent", "parent"], FOLDER, ["admin"], true]],
                }),
              ],
            },
          );

          putVerdicts(FOLDER, {read: {reads: [FOLDER, GRANT], verdict: KEY}});

          const documentUpdate = () =>
            can(
              Type.bitstring(ALICE),
              Type.atom("update"),
              document({folder_id: FOLDER_ID}),
            );

          putFolder({[KEY]: true});

          assert.deepStrictEqual(documentUpdate(), Type.boolean(true));

          pendingWrite(FOLDER, FOLDER_ID);

          assert.deepStrictEqual(documentUpdate(), Type.boolean(false));
        });

        // The reference reads only the rows its chain leads to, and a changed struct is not the row.
        it("grants on a verdict while a pending write names another row of the rule's type", () => {
          putDocument({$verdicts: {[KEY]: true}});
          pendingWrite(DOCUMENT, OTHER_DOC);

          assert.deepStrictEqual(documentReads(ALICE), Type.boolean(true));
        });
      });

      // A client holds only the rows its user may read, so a delegation, a role reference or a set
      // reading a related row it doesn't hold is unknown, and the operation's verdict answers, as for
      // a path.
      describe("on a related row this client doesn't hold", () => {
        const DELETE_KEY = "delete:0011223344556677";
        const LABEL_KEY = "update:7766554433221100";

        const toFolderParent = ["rel", ["folder", "parent"], FOLDER, ["admin"]];

        const documentDeletes = (
          userId,
          entity = document({folder_id: FOLDER_ID}),
        ) => can(Type.bitstring(userId), Type.atom("delete"), entity);

        const delegatingModel = () => {
          defineModel(
            {delete: [rule({via: ["update", ["folder"]]})]},
            {update: [rule({predicates: [["archived", "==", false]]})]},
          );

          putVerdicts(DOCUMENT, {
            delete: {reads: [FOLDER], verdict: DELETE_KEY},
          });
        };

        const referencingModel = () => {
          defineModel({delete: [rule({to: [toFolderParent]})]});

          putVerdicts(DOCUMENT, {
            delete: {reads: [FOLDER, GRANT], verdict: DELETE_KEY},
          });
        };

        beforeEach(() => {
          LocalDatabase.actorKey = ALICE;
          LocalDatabase.actorEntityId = ALICE;
        });

        it("answers a delegation through a row it doesn't hold from the verdict", () => {
          delegatingModel();
          putDocument({$verdicts: {[DELETE_KEY]: true}});

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(true));
        });

        // Control: the verdict alone answers, and only for the session's user.
        it("grants nothing on a false verdict or another user's on a delegation through a row it doesn't hold", () => {
          delegatingModel();
          putDocument({$verdicts: {[DELETE_KEY]: false}});

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(false));

          putDocument({$verdicts: {[DELETE_KEY]: true}});

          assert.deepStrictEqual(documentDeletes(BOB), Type.boolean(false));
        });

        // Control: the held folder's rule decides, whatever the verdict.
        it("answers a delegation to a held row from that row, whatever the verdict", () => {
          delegatingModel();
          putDocument({$verdicts: {[DELETE_KEY]: false}});
          putFolder();

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(true));
        });

        // Control: an empty reference leads nowhere, which holds nothing on the server either.
        it("grants nothing on a delegation through an empty reference, whatever the verdict", () => {
          delegatingModel();
          putDocument({$verdicts: {[DELETE_KEY]: true}, folder_id: null});

          assert.deepStrictEqual(
            documentDeletes(ALICE, document({folder_id: null})),
            Type.boolean(false),
          );
        });

        it("answers a role reference through a row it doesn't hold from the verdict", () => {
          referencingModel();
          putDocument({$verdicts: {[DELETE_KEY]: true}});

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(true));
        });

        // Control: the held folder names its parent, on which the grant decides, whatever the
        // verdict.
        it("answers a role reference through a held row from the grants, whatever the verdict", () => {
          referencingModel();
          putDocument({$verdicts: {[DELETE_KEY]: false}});
          LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: PARENT_ID});

          LocalDatabase.putRow(
            GRANT,
            grantRow({
              entity_id: PARENT_ID,
              entity_type: FOLDER,
              role: "admin",
            }),
          );

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(true));
        });

        // Control: the held folder names no parent, so the role is held on no row, on the server too.
        it("grants nothing on a role reference through a held row whose reference is empty, whatever the verdict", () => {
          referencingModel();
          putDocument({$verdicts: {[DELETE_KEY]: true}});
          LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: null});

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(false));
        });

        it("answers a field's role reference through a row it doesn't hold from the field's verdict", () => {
          defineModel({"update:title": [rule({to: [toFolderParent]})]});

          putVerdicts(DOCUMENT, {
            "update:title": {reads: [FOLDER, GRANT], verdict: LABEL_KEY},
          });

          putDocument({$verdicts: {[LABEL_KEY]: true}});

          assert.deepStrictEqual(
            can(
              Type.bitstring(ALICE),
              updateOf(Type.atom("title")),
              document({folder_id: FOLDER_ID}),
            ),
            Type.boolean(true),
          );
        });

        // Control: an any over a set this client holds none of is unknown already, and the verdict
        // answers it.
        it("answers an any over a set it holds no matching row of from the verdict", () => {
          defineModel({
            delete: [
              rule({
                predicates: [{filter: [], quantifier: "any", source: ["tags"]}],
              }),
            ],
          });

          putVerdicts(DOCUMENT, {
            delete: {reads: [DOCUMENT, TAG], verdict: DELETE_KEY},
          });

          putDocument({$verdicts: {[DELETE_KEY]: true}});

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(true));
        });

        // Control: no verdict answers a create, so the held folder's create rule, which reads a
        // parent this client doesn't hold, leaves the delegation to it open, and with no verdict of
        // its own the document's delete is no.
        it("grants nothing on a delegation to a create the held row's rules leave open", () => {
          defineModel(
            {delete: [rule({via: ["create", ["folder"]]})]},
            {
              create: [
                rule({predicates: [[["parent", "archived"], "==", false]]}),
              ],
            },
          );

          putDocument({});
          LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, parent_id: PARENT_ID});

          assert.deepStrictEqual(documentDeletes(ALICE), Type.boolean(false));
        });
      });

      // The verdict answers the operation whole, so the rows this client holds answer first, and the
      // verdict only where they leave the answer open.
      describe("on an operation's rules", () => {
        const FIELD_KEY = "update:8899aabbccddeeff";
        const UPDATE_KEY = "update:44556677aabbccdd";

        const noTags = {filter: [], quantifier: "none", source: ["tags"]};

        it("grants on a rule the held rows decide, whatever the verdict", () => {
          defineModel(
            {},
            {
              read: [
                rule({predicates: [noPublic]}),
                rule({predicates: [["name", "==", "Plans"]]}),
              ],
            },
          );

          putVerdicts(FOLDER, FOLDER_VERDICTS);

          LocalDatabase.putRow(FOLDER, {
            archived: false,
            id: FOLDER_ID,
            kind: null,
            name: "Plans",
            parent_id: null,
            $verdicts: {[KEY]: false},
          });

          assert.deepStrictEqual(
            can(Type.nil(), Type.atom("read"), folder({name: "Plans"})),
            Type.boolean(true),
          );
        });

        it("grants nothing when the held rows refute every rule, whatever the verdict", () => {
          defineModel(
            {},
            {read: [rule({predicates: [["name", "==", "Plans"], noPublic]})]},
          );

          putVerdicts(FOLDER, FOLDER_VERDICTS);
          putFolder({[KEY]: true});

          assert.deepStrictEqual(
            can(Type.nil(), Type.atom("read"), folder()),
            Type.boolean(false),
          );
        });

        it("answers a field from its own verdict", () => {
          defineModel({"update:title": [rule({predicates: [noTags]})]});

          putVerdicts(DOCUMENT, {
            "update:title": {reads: [DOCUMENT, TAG], verdict: FIELD_KEY},
          });

          for (const verdict of [true, false]) {
            putDocument({$verdicts: {[FIELD_KEY]: verdict}});

            assert.deepStrictEqual(
              can(
                Type.nil(),
                updateOf(Type.atom("title")),
                document({folder_id: FOLDER_ID}),
              ),
              Type.boolean(verdict),
            );
          }
        });

        // The field's own lines hold nothing the held rows leave open, so the whole row's verdict
        // answers it.
        it("answers a field with no verdict of its own from the whole row's", () => {
          defineModel({
            update: [rule({predicates: [noTags]})],
            "update:title": [rule({predicates: [["public", "==", true]]})],
          });

          putVerdicts(DOCUMENT, {
            update: {reads: [DOCUMENT, TAG], verdict: UPDATE_KEY},
          });

          for (const verdict of [true, false]) {
            putDocument({$verdicts: {[UPDATE_KEY]: verdict}});

            for (const field of ["title", "summary"]) {
              assert.deepStrictEqual(
                can(
                  Type.nil(),
                  updateOf(Type.atom(field)),
                  document({folder_id: FOLDER_ID}),
                ),
                Type.boolean(verdict),
              );
            }
          }
        });

        // The field's own verdict answers it, so a row missing it answers no rather than the whole
        // row's.
        it("answers a field whose verdict the row lacks no, whatever the whole row's", () => {
          defineModel({"update:title": [rule({predicates: [noTags]})]});

          putVerdicts(DOCUMENT, {
            update: {reads: [DOCUMENT, TAG], verdict: UPDATE_KEY},
            "update:title": {reads: [DOCUMENT, TAG], verdict: FIELD_KEY},
          });

          putDocument({$verdicts: {[UPDATE_KEY]: true}});

          assert.deepStrictEqual(
            can(
              Type.nil(),
              updateOf(Type.atom("title")),
              document({folder_id: FOLDER_ID}),
            ),
            Type.boolean(false),
          );
        });

        // The title is answered from its verdict and the summary from the held row, and both have to
        // hold.
        it("answers several fields, each from its own verdict or the held rows", () => {
          defineModel({
            "update:summary": [rule({predicates: [["public", "==", true]]})],
            "update:title": [rule({predicates: [noTags]})],
          });

          putVerdicts(DOCUMENT, {
            "update:title": {reads: [DOCUMENT, TAG], verdict: FIELD_KEY},
          });

          const fieldsUpdate = (isPublic) => {
            putDocument({$verdicts: {[FIELD_KEY]: true}, public: isPublic});

            return can(
              Type.nil(),
              Type.tuple([
                Type.atom("update"),
                Type.list([Type.atom("summary"), Type.atom("title")]),
              ]),
              document({folder_id: FOLDER_ID, public: isPublic}),
            );
          };

          assert.deepStrictEqual(fieldsUpdate(true), Type.boolean(true));
          assert.deepStrictEqual(fieldsUpdate(false), Type.boolean(false));
        });

        // The document's update rule asks the folder's delete rule, which the held rows leave open,
        // so the folder row's delete verdict answers.
        it("answers a delegation from the related row's verdict on the operation it asks", () => {
          defineModel(
            {update: [rule({via: ["delete", ["folder"]]})]},
            {delete: [rule({predicates: [noPublic]})]},
          );

          putVerdicts(FOLDER, {
            delete: {
              reads: [DOCUMENT, FOLDER],
              verdict: "delete:00112233aabbccdd",
            },
          });

          for (const verdict of [true, false]) {
            putFolder({"delete:00112233aabbccdd": verdict});

            assert.deepStrictEqual(
              can(
                Type.nil(),
                Type.atom("update"),
                document({folder_id: FOLDER_ID}),
              ),
              Type.boolean(verdict),
            );
          }
        });

        it("grants nothing on a rule the held rows leave open when the build bakes no verdicts", () => {
          defineModel({}, {read: [rule({predicates: [noPublic]})]});
          putFolder({[KEY]: true});

          assert.deepStrictEqual(
            can(Type.nil(), Type.atom("read"), folder()),
            Type.boolean(false),
          );
        });

        // The baked verdicts are a plain object, so an operation spelled like one of
        // Object.prototype's properties must find no verdict rather than the property.
        it("answers no for an operation the build bakes no verdict under", () => {
          defineModel({constructor: [rule({predicates: [noTags]})]});
          globalThis.Hologram.sync.model[DOCUMENT].operations.push(
            "constructor",
          );
          putVerdicts(DOCUMENT, {});
          putDocument({$verdicts: {[KEY]: true}});

          assert.deepStrictEqual(
            can(
              Type.nil(),
              Type.atom("constructor"),
              document({folder_id: FOLDER_ID}),
            ),
            Type.boolean(false),
          );
        });
      });
    });

    // Mirrors "can?/4 for one specific change" of test/elixir/hologram/auth_test.exs.
    describe("can?/4", () => {
      const canChange = Elixir_Hologram_Auth["can?/4"];

      afterEach(() => {
        LocalDatabase.actorEntityId = null;
      });

      const update = Type.atom("update");
      const alice = Type.bitstring(ALICE);

      const values = (entries) =>
        Type.keywordList(
          Object.entries(entries).map(([name, value]) => [
            Type.atom(name),
            value,
          ]),
        );

      const enumValue = (label) => Type.atom(label);
      const ref = (id) => Type.bitstring(id);

      const approving = rule({
        new: {predicates: [[{name: "status", outer: 1}, "==", "published"]]},
      });

      const putFolder = (id, overrides = {}) =>
        LocalDatabase.putRow(FOLDER, {
          archived: false,
          id,
          name: null,
          parent_id: null,
          ...overrides,
        });

      const defineUpdate = (key, updateRule, folderPolicy = {}) => {
        defineModel({[key]: [updateRule]}, folderPolicy);
        globalThis.Hologram.sync.model[DOCUMENT].constraints = {};
        globalThis.Hologram.sync.model[DOCUMENT].defaults = {};
        globalThis.Hologram.sync.model[DOCUMENT].frameworkFields = [];
        globalThis.Hologram.sync.model[DOCUMENT].updateNames = ["archive"];
        Model.reset();
      };

      const asks = (operation, entries, entity = document(), user = alice) =>
        canChange(user, operation, entity, values(entries));

      const entryless = () =>
        Type.map([
          [Type.atom("__meta__"), Model.emptyMetadata()],
          [Type.atom("__struct__"), Type.alias("MyApp.Nothing")],
        ]);

      it("answers :update on the row the values leave", () => {
        defineUpdate("update:status", approving);

        assert.deepStrictEqual(
          asks(update, {status: enumValue("published")}),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          asks(update, {status: enumValue("review")}),
          Type.boolean(false),
        );
      });

      it("needs every changed field covered for :update", () => {
        defineUpdate("update:status", approving);

        assert.deepStrictEqual(
          asks(update, {
            status: enumValue("published"),
            title: Type.bitstring("x"),
          }),
          Type.boolean(false),
        );
      });

      it("keeps a bare name reading the stored value", () => {
        defineUpdate(
          "update:status",
          rule({
            new: {
              predicates: [
                ["status", "==", "draft"],
                [{name: "status", outer: 1}, "==", "published"],
              ],
            },
          }),
        );

        const published = {status: enumValue("published")};

        assert.deepStrictEqual(
          asks(update, published, document({status: "draft"})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          asks(update, published, document({status: "review"})),
          Type.boolean(false),
        );
      });

      it("asks a name's rules", () => {
        defineUpdate("archive", approving);

        const archive = Type.atom("archive");

        assert.deepStrictEqual(
          asks(archive, {status: enumValue("published")}),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          asks(archive, {status: enumValue("review")}),
          Type.boolean(false),
        );
      });

      it("asks a field's rules whatever the values name", () => {
        defineUpdate("update:status", approving);

        assert.deepStrictEqual(
          asks(updateOf(Type.atom("status")), {
            status: enumValue("published"),
            title: Type.bitstring("x"),
          }),
          Type.boolean(true),
        );
      });

      it("takes the values as a map", () => {
        defineUpdate("update:status", approving);

        assert.deepStrictEqual(
          canChange(
            alice,
            update,
            document(),
            Type.map([[Type.atom("status"), enumValue("published")]]),
          ),
          Type.boolean(true),
        );
      });

      it("follows a new reference along a path", () => {
        defineUpdate(
          "update:folder",
          rule({
            new: {
              predicates: [
                [{name: ["folder", "archived"], outer: 1}, "==", false],
              ],
            },
          }),
        );

        putFolder(FOLDER_ID, {archived: false});
        putFolder(PARENT_ID, {archived: true});

        assert.deepStrictEqual(
          asks(update, {folder_id: ref(FOLDER_ID)}),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          asks(update, {folder_id: ref(PARENT_ID)}),
          Type.boolean(false),
        );
      });

      it("answers no for a path to a row this client doesn't hold", () => {
        defineUpdate(
          "update:folder",
          rule({
            new: {
              predicates: [
                [{name: ["folder", "archived"], outer: 1}, "==", false],
              ],
            },
          }),
        );

        assert.deepStrictEqual(
          asks(update, {folder_id: ref(FOLDER_ID)}),
          Type.boolean(false),
        );
      });

      describe("a value this client can't judge as the server does", () => {
        const datetimeWith = (changes) =>
          Type.struct(
            "DateTime",
            Object.entries({
              calendar: Type.alias("Calendar.ISO"),
              day: Type.integer(1),
              hour: Type.integer(0),
              microsecond: Type.tuple([Type.integer(0), Type.integer(6)]),
              minute: Type.integer(0),
              month: Type.integer(1),
              second: Type.integer(0),
              std_offset: Type.integer(0),
              time_zone: Type.bitstring("Etc/UTC"),
              utc_offset: Type.integer(0),
              year: Type.integer(2026),
              zone_abbr: Type.bitstring("UTC"),
              ...changes,
            })
              .filter(([_name, value]) => value !== undefined)
              .map(([name, value]) => [Type.atom(name), value]),
          );

        const datetimeInYear = (year, month = 1) =>
          datetimeWith({month: Type.integer(month), year: Type.integer(year)});

        const otherCalendar = Type.alias("MyApp.Calendar");

        const newIs = (name, operator, value) =>
          rule({new: {predicates: [[{name, outer: 1}, operator, value]]}});

        const defineFormat = (value) => {
          defineUpdate("update:title", newIs("title", "==", value));

          globalThis.Hologram.sync.model[DOCUMENT].constraints.title = {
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
          };

          Model.reset();
        };

        it("doesn't grant on a date past what a JavaScript date holds", () => {
          defineUpdate("update:due_on", newIs("due_on", "!=", "2026-01-01"));

          const farDate = Type.struct("Date", [
            [Type.atom("calendar"), Type.alias("Calendar.ISO")],
            [Type.atom("day"), Type.integer(1)],
            [Type.atom("month"), Type.integer(1)],
            [Type.atom("year"), Type.integer(280000)],
          ]);

          assert.deepStrictEqual(
            asks(update, {due_on: farDate}, document({due_on: "2025-06-01"})),
            Type.boolean(false),
          );
        });

        it("reads a datetime past what the database holds as the stored value, as the server does", () => {
          defineUpdate(
            "update:held_at",
            newIs("held_at", "<", "2026-01-01T00:00:00.000000Z"),
          );

          assert.deepStrictEqual(
            asks(
              update,
              {held_at: datetimeInYear(300000)},
              document({held_at: "2025-06-01T00:00:00.000000Z"}),
            ),
            Type.boolean(true),
          );
        });

        it("still judges an ordinary date", () => {
          defineUpdate(
            "update:held_at",
            newIs("held_at", "<", "2026-01-01T00:00:00.000000Z"),
          );

          assert.deepStrictEqual(
            asks(update, {held_at: datetimeInYear(2025)}),
            Type.boolean(true),
          );
        });

        it("reads a too big integer both tiers refuse as the stored value", () => {
          defineUpdate("update:count", newIs("count", "<=", 100));

          assert.deepStrictEqual(
            asks(
              update,
              {count: Type.integer(2n ** 63n)},
              document({count: 5}),
            ),
            Type.boolean(true),
          );
        });

        it("compares a big number with a small one", () => {
          defineUpdate("update:rating", newIs("rating", ">", 0.0));

          assert.deepStrictEqual(
            asks(update, {rating: Type.float(1.0e16)}),
            Type.boolean(true),
          );
        });

        it("reads a non-text value of an attribute with a format as the stored value", () => {
          defineFormat("old");

          assert.deepStrictEqual(
            asks(
              update,
              {title: Bitstring.fromBytes([255])},
              document({title: "old"}),
            ),
            Type.boolean(true),
          );
        });

        it("doesn't grant on a non-ASCII value of an attribute with a format", () => {
          defineFormat("a b");

          assert.deepStrictEqual(
            asks(update, {title: Type.bitstring("a b")}),
            Type.boolean(false),
          );
        });

        it("reads a non-ASCII value both tiers refuse as the stored value", () => {
          defineFormat("old");

          globalThis.Hologram.sync.model[
            DOCUMENT
          ].constraints.title.max_length = 3;

          Model.reset();

          assert.deepStrictEqual(
            asks(
              update,
              {title: Type.bitstring("\u00E9\u00E9\u00E9\u00E9")},
              document({title: "old"}),
            ),
            Type.boolean(true),
          );
        });

        it("reads a far date both tiers refuse as the stored value", () => {
          const stored = "2026-01-01T00:00:00.000000Z";

          defineUpdate("update:held_at", newIs("held_at", "==", stored));

          assert.deepStrictEqual(
            asks(
              update,
              {held_at: datetimeInYear(300000, 13)},
              document({held_at: stored}),
            ),
            Type.boolean(true),
          );
        });

        it("reads a map with a calendar on a text field as the stored value", () => {
          defineUpdate("update:title", newIs("title", "==", "old"));

          const notText = Type.map([
            [Type.atom("calendar"), Type.alias("MyApp.Calendar")],
          ]);

          assert.deepStrictEqual(
            asks(update, {title: notText}, document({title: "old"})),
            Type.boolean(true),
          );
        });

        it("reads a plain map with a far year on a date field as the stored value", () => {
          defineUpdate("update:due_on", newIs("due_on", "==", null));

          const plainMap = Type.map([
            [Type.atom("year"), Type.integer(10n ** 16n)],
          ]);

          assert.deepStrictEqual(
            asks(update, {due_on: plainMap}),
            Type.boolean(true),
          );
        });

        it("reads a date with a year past what a number holds as the stored value", () => {
          defineUpdate("update:due_on", newIs("due_on", "==", null));

          const farDate = Type.struct("Date", [
            [Type.atom("calendar"), Type.alias("Calendar.ISO")],
            [Type.atom("day"), Type.integer(1)],
            [Type.atom("month"), Type.integer(1)],
            [Type.atom("year"), Type.integer(10n ** 309n)],
          ]);

          assert.deepStrictEqual(
            asks(update, {due_on: farDate}),
            Type.boolean(true),
          );
        });

        it("doesn't read a datetime with a year past what a number holds as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          assert.deepStrictEqual(
            asks(update, {held_at: datetimeInYear(10n ** 309n)}),
            Type.boolean(false),
          );
        });

        // Exact math moves year 300_000_000 back to 2027 with this offset, so the server accepts it.
        it("doesn't read a datetime with an offset past what a number holds as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          const farDatetime = datetimeWith({
            utc_offset: Type.integer(9_467_021_632_780_800n),
            year: Type.integer(300_000_000),
          });

          assert.deepStrictEqual(
            asks(update, {held_at: farDatetime}),
            Type.boolean(false),
          );
        });

        it("reads a datetime with a year past what a number holds and a field that isn't an integer as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          const farDatetime = datetimeWith({
            hour: Type.float(1.5),
            year: Type.integer(10n ** 309n),
          });

          assert.deepStrictEqual(
            asks(update, {held_at: farDatetime}),
            Type.boolean(true),
          );
        });

        it("reads a time on a date field as the stored value, whatever its calendar", () => {
          defineUpdate("update:due_on", newIs("due_on", "==", null));

          const notDate = Type.struct("Time", [
            [Type.atom("calendar"), Type.alias("MyApp.Calendar")],
          ]);

          assert.deepStrictEqual(
            asks(update, {due_on: notDate}),
            Type.boolean(true),
          );
        });

        it("reads a date in another calendar as the stored value", () => {
          defineUpdate("update:due_on", newIs("due_on", "==", null));

          const otherDate = Type.struct("Date", [
            [Type.atom("calendar"), otherCalendar],
            [Type.atom("day"), Type.integer(1)],
            [Type.atom("month"), Type.integer(13)],
            [Type.atom("year"), Type.integer(2026)],
          ]);

          assert.deepStrictEqual(
            asks(update, {due_on: otherDate}),
            Type.boolean(true),
          );
        });

        it("reads a date in another calendar with a field that isn't an integer as the stored value", () => {
          defineUpdate("update:due_on", newIs("due_on", "==", null));

          const otherDate = Type.struct("Date", [
            [Type.atom("calendar"), otherCalendar],
            [Type.atom("day"), Type.integer(1)],
            [Type.atom("month"), Type.float(6.5)],
            [Type.atom("year"), Type.integer(2026)],
          ]);

          assert.deepStrictEqual(
            asks(update, {due_on: otherDate}),
            Type.boolean(true),
          );
        });

        it("reads a time in another calendar as the stored value", () => {
          defineUpdate("update:opens_at", newIs("opens_at", "==", null));
          globalThis.Hologram.sync.model[DOCUMENT].attributes.opens_at = "time";
          Model.reset();

          const otherTime = Type.struct("Time", [
            [Type.atom("calendar"), otherCalendar],
            [Type.atom("hour"), Type.integer(9)],
            [
              Type.atom("microsecond"),
              Type.tuple([Type.integer(0), Type.integer(0)]),
            ],
            [Type.atom("minute"), Type.integer(0)],
            [Type.atom("second"), Type.integer(0)],
          ]);

          assert.deepStrictEqual(
            asks(update, {opens_at: otherTime}, document({opens_at: null})),
            Type.boolean(true),
          );
        });

        it("doesn't read a datetime in another calendar as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          assert.deepStrictEqual(
            asks(update, {held_at: datetimeWith({calendar: otherCalendar})}),
            Type.boolean(false),
          );
        });

        it("reads a datetime in another calendar with no UTC offset as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          const otherDatetime = datetimeWith({
            calendar: otherCalendar,
            utc_offset: undefined,
          });

          assert.deepStrictEqual(
            asks(update, {held_at: otherDatetime}),
            Type.boolean(true),
          );
        });

        it("reads a datetime in another calendar with a UTC offset that isn't an integer as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          const otherDatetime = datetimeWith({
            calendar: otherCalendar,
            utc_offset: Type.float(0.5),
          });

          assert.deepStrictEqual(
            asks(update, {held_at: otherDatetime}),
            Type.boolean(true),
          );
        });

        it("reads a datetime in another calendar with a field that isn't an integer as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          const otherDatetime = datetimeWith({
            calendar: otherCalendar,
            hour: Type.float(1.5),
          });

          assert.deepStrictEqual(
            asks(update, {held_at: otherDatetime}),
            Type.boolean(true),
          );
        });

        it("reads a datetime in another calendar with a microsecond that isn't a pair as the stored value", () => {
          defineUpdate("update:held_at", newIs("held_at", "==", null));

          const otherDatetime = datetimeWith({
            calendar: otherCalendar,
            microsecond: Type.integer(0),
          });

          assert.deepStrictEqual(
            asks(update, {held_at: otherDatetime}),
            Type.boolean(true),
          );
        });

        it("still judges an ASCII value of an attribute with a format", () => {
          defineFormat("ab");

          assert.deepStrictEqual(
            asks(update, {title: Type.bitstring("ab")}),
            Type.boolean(true),
          );
        });
      });

      describe("the timestamp a write moves", () => {
        const STORED_AT = "2026-01-01T00:00:00.000000Z";

        const defineStamped = (constraint) => {
          defineUpdate(
            "update:title",
            rule({
              new: {
                predicates: [
                  [
                    {name: "updated_at", outer: 1},
                    "==",
                    {attribute: "updated_at"},
                  ],
                ],
              },
            }),
          );

          const entry = globalThis.Hologram.sync.model[DOCUMENT];

          entry.attributes.updated_at = "datetime";
          entry.constraints.title = {...constraint, optional: true};

          Model.reset();
        };

        const asksTitle = (text) =>
          asks(
            updateOf(Type.atom("title")),
            {title: Type.bitstring(text)},
            document({updated_at: STORED_AT}),
          );

        it("stays undecided when every value is one both tiers refuse", () => {
          defineStamped({max_length: 3});

          assert.deepStrictEqual(asksTitle("too long"), Type.boolean(false));
        });

        it("stays undecided for a value that can land", () => {
          defineStamped({max_length: 3});

          assert.deepStrictEqual(asksTitle("ok"), Type.boolean(false));
        });

        it("stays undecided for a value only a format refuses", () => {
          defineStamped({
            format: {
              opts: Type.list([]),
              parsed: [0, [[8, 0], "x", [8, 1]]],
              source: "^x$",
            },
          });

          assert.deepStrictEqual(asksTitle("no"), Type.boolean(false));
        });

        it("stays undecided beside a value that can land", () => {
          defineStamped({max_length: 3});

          globalThis.Hologram.sync.model[DOCUMENT].policy["update:status"] = [
            rule(),
          ];

          Model.reset();

          assert.deepStrictEqual(
            asks(
              update,
              {
                status: enumValue("published"),
                title: Type.bitstring("too long"),
              },
              document({updated_at: STORED_AT}),
            ),
            Type.boolean(false),
          );
        });

        it("stays undecided for a datetime in another calendar", () => {
          defineStamped({max_length: 3});

          globalThis.Hologram.sync.model[DOCUMENT].policy["update:held_at"] =
            globalThis.Hologram.sync.model[DOCUMENT].policy["update:title"];

          Model.reset();

          const otherCalendar = Type.struct("DateTime", [
            [Type.atom("calendar"), Type.alias("MyApp.Calendar")],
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
            [Type.atom("utc_offset"), Type.integer(0)],
            [Type.atom("year"), Type.integer(2026)],
            [Type.atom("zone_abbr"), Type.bitstring("UTC")],
          ]);

          assert.deepStrictEqual(
            asks(
              update,
              {held_at: otherCalendar},
              document({updated_at: STORED_AT}),
            ),
            Type.boolean(false),
          );
        });

        it("keeps a bare name reading the stored timestamp when no value can land", () => {
          defineUpdate(
            "update:title",
            rule({new: {predicates: [["updated_at", "==", STORED_AT]]}}),
          );

          const entry = globalThis.Hologram.sync.model[DOCUMENT];

          entry.attributes.updated_at = "datetime";
          entry.constraints.title = {max_length: 3, optional: true};

          Model.reset();

          assert.deepStrictEqual(asksTitle("too long"), Type.boolean(true));
        });
      });

      describe("a server-only value", () => {
        const defineServerOnlyUpdate = (key, operator, value) => {
          const updateRule = rule({
            new: {predicates: [[{name: "title", outer: 1}, operator, value]]},
          });

          defineUpdate(key, updateRule);
          globalThis.Hologram.sync.model[DOCUMENT].serverOnly = ["title"];
          Model.reset();
        };

        it("leaves a rule reading it undecided, whatever it is", () => {
          const given = [
            Model.serverOnly("title"),
            Type.bitstring("new"),
            Type.integer(1),
            Type.nil(),
          ];

          for (const [operator, value] of [
            ["==", "new"],
            ["!=", "new"],
            ["==", "old"],
            ["!=", "old"],
            ["==", null],
            ["!=", null],
          ]) {
            defineServerOnlyUpdate("update:title", operator, value);

            for (const title of given) {
              assert.deepStrictEqual(
                asks(update, {title}, document({title: "old"})),
                Type.boolean(false),
              );
            }
          }
        });

        it("decides a rule not reading it", () => {
          defineUpdate("update", approving);
          globalThis.Hologram.sync.model[DOCUMENT].serverOnly = ["title"];
          Model.reset();

          assert.deepStrictEqual(
            asks(update, {
              status: enumValue("published"),
              title: Type.integer(1),
            }),
            Type.boolean(true),
          );
        });

        it("isn't grounds for refusing a write on a rule reading it", () => {
          defineServerOnlyUpdate("update:title", "==", "new");

          for (const title of [
            Type.bitstring("other"),
            Type.integer(1),
            Type.nil(),
          ]) {
            refuseDeniedChange(DOCUMENT, DOC, {title}, {}, [], () => []);
          }
        });

        it("isn't grounds for refusing a write that its validity is part of the refusal of", () => {
          defineUpdate("update:title", approving);
          globalThis.Hologram.sync.model[DOCUMENT].serverOnly = ["title"];
          Model.reset();

          const changes = {
            status: enumValue("draft"),
            title: Type.integer(1),
          };

          refuseDeniedChange(DOCUMENT, DOC, changes, {}, [], () => []);
        });
      });

      describe("rules that don't read the row after the change", () => {
        const KEY = "update:00112233aabbccdd";

        const delegated = rule({via: ["read", ["folder"]]});

        const neverTitle = rule({
          new: {predicates: [[{name: "title", outer: 1}, "==", "never"]]},
        });

        const stored = (verdict) => {
          LocalDatabase.actorEntityId = ALICE;

          LocalDatabase.putRow(DOCUMENT, {
            author_id: null,
            folder_id: FOLDER_ID,
            id: DOC,
            public: false,
            title: null,
            $verdicts: {[KEY]: verdict},
          });

          return Model.box(DOCUMENT, LocalDatabase.getRow(DOCUMENT, DOC));
        };

        const putVerdict = (key) => {
          globalThis.Hologram.sync.model[DOCUMENT].verdicts = {
            [key]: {reads: [DOCUMENT, FOLDER], verdict: KEY},
          };
        };

        const title = {title: Type.bitstring("y")};

        it("answers from a field's true verdict where the held rows leave it open", () => {
          defineUpdate("update:title", delegated);
          putVerdict("update:title");

          assert.deepStrictEqual(
            asks(update, title, stored(true)),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            asks(updateOf(Type.atom("title")), title, stored(true)),
            Type.boolean(true),
          );
        });

        it("answers from the whole-row verdict beside a field rule reading the change", () => {
          defineUpdate("update:title", neverTitle);
          globalThis.Hologram.sync.model[DOCUMENT].policy.update = [delegated];
          putVerdict("update");
          Model.reset();

          assert.deepStrictEqual(
            asks(update, title, stored(true)),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            asks(update, title, stored(false)),
            Type.boolean(false),
          );
        });

        it("takes no verdict from whole-row rules that read the change", () => {
          defineUpdate("update:title", neverTitle);

          globalThis.Hologram.sync.model[DOCUMENT].policy.update = [
            rule({
              new: {predicates: [{can: ["read", ["folder"]]}]},
              via: ["read", ["folder"]],
            }),
          ];

          putVerdict("update");
          Model.reset();

          assert.deepStrictEqual(
            asks(update, title, stored(true)),
            Type.boolean(false),
          );
        });

        it("answers from a field's false verdict", () => {
          defineUpdate("update:title", delegated);
          putVerdict("update:title");

          assert.deepStrictEqual(
            asks(update, title, stored(false)),
            Type.boolean(false),
          );
        });

        it("answers a name from its verdict", () => {
          defineUpdate("archive", delegated);
          putVerdict("archive");

          assert.deepStrictEqual(
            asks(Type.atom("archive"), title, stored(true)),
            Type.boolean(true),
          );
        });

        it("takes no verdict for a field one of whose rules reads the row after the change", () => {
          defineUpdate(
            "update:title",
            rule({
              new: {predicates: [[{name: "title", outer: 1}, "==", "y"]]},
              via: ["read", ["folder"]],
            }),
          );

          putVerdict("update:title");

          assert.deepStrictEqual(
            asks(update, title, stored(true)),
            Type.boolean(false),
          );
        });

        it("takes no verdict for a name one of whose rules reads the row after the change", () => {
          defineUpdate(
            "archive",
            rule({
              new: {predicates: [[{name: "title", outer: 1}, "==", "y"]]},
              via: ["read", ["folder"]],
            }),
          );

          putVerdict("archive");

          assert.deepStrictEqual(
            asks(Type.atom("archive"), title, stored(true)),
            Type.boolean(false),
          );
        });
      });

      describe("a role on the row after the change", () => {
        const member = rule({
          new: {predicates: [{hasRole: [["folder"], FOLDER, ["viewer"]]}]},
        });

        it("answers by the grant on the row the new reference names", () => {
          defineUpdate("update:folder", member);
          putFolder(FOLDER_ID);
          putFolder(PARENT_ID);

          LocalDatabase.putRow(
            GRANT,
            grantRow({entity_id: FOLDER_ID, entity_type: FOLDER}),
          );

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(PARENT_ID)}),
            Type.boolean(false),
          );
        });

        it("answers a visitor no", () => {
          defineUpdate("update:folder", member);

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}, document(), Type.nil()),
            Type.boolean(false),
          );
        });
      });

      describe("an operation on the row the row after the change leads to", () => {
        const delegating = rule({
          new: {predicates: [{can: ["read", ["folder"]]}]},
        });

        const openFolders = {
          read: [rule({predicates: [["archived", "==", false]]})],
        };

        it("asks the row the new reference names", () => {
          defineUpdate("update:folder", delegating, openFolders);
          putFolder(FOLDER_ID, {archived: false});
          putFolder(PARENT_ID, {archived: true});

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(PARENT_ID)}),
            Type.boolean(false),
          );
        });

        it("answers no for an empty new reference", () => {
          defineUpdate("update:folder", delegating, openFolders);
          globalThis.Hologram.sync.model[
            DOCUMENT
          ].relationships.folder.optional = true;
          Model.reset();
          putFolder(FOLDER_ID, {archived: false});

          const inFolder = document({folder_id: FOLDER_ID});

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}, inFolder),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            asks(update, {folder_id: Type.nil()}, inFolder),
            Type.boolean(false),
          );
        });
      });

      describe("a quantifier over the row after the change", () => {
        const tagged = (quantifier) =>
          rule({
            new: {
              predicates: [
                {
                  filter: [["name", "==", "urgent"]],
                  quantifier,
                  source: {name: ["tags"], outer: 1},
                },
              ],
            },
          });

        const inFolder = (quantifier) =>
          rule({
            new: {
              predicates: [
                {
                  filter: [["title", "==", "x"]],
                  quantifier,
                  source: {name: ["folder", "documents"], outer: 1},
                },
              ],
            },
          });

        it("decides on held rows of a set the change can't move a row into", () => {
          defineUpdate("update:title", tagged("any"));
          LocalDatabase.putRow(TAG, {id: TAG_ID, name: "urgent"});
          LocalDatabase.addFact(DOCUMENT, "tags", DOC, TAG_ID);

          assert.deepStrictEqual(
            asks(update, {title: Type.bitstring("y")}),
            Type.boolean(true),
          );
        });

        it("answers no for a set whose hops land on the changed type", () => {
          defineUpdate("update:folder", inFolder("any"));
          putFolder(FOLDER_ID);

          LocalDatabase.putRow(DOCUMENT, {
            folder_id: FOLDER_ID,
            id: OTHER_DOC,
            title: "x",
          });

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}),
            Type.boolean(false),
          );
        });
      });

      it("reads a value failing its declaration as stored", () => {
        defineUpdate("update:status", approving);

        assert.deepStrictEqual(
          asks(
            update,
            {status: enumValue("bogus")},
            document({status: "published"}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          asks(
            update,
            {status: enumValue("bogus")},
            document({status: "draft"}),
          ),
          Type.boolean(false),
        );
      });

      it("answers no on a timestamp the write will move", () => {
        defineUpdate(
          "update:title",
          rule({
            new: {
              predicates: [[{name: "updated_at", outer: 1}, "==", null]],
            },
          }),
        );

        globalThis.Hologram.sync.model[DOCUMENT].attributes.updated_at =
          "datetime";

        Model.reset();

        assert.deepStrictEqual(
          asks(update, {title: Type.bitstring("x")}),
          Type.boolean(false),
        );
      });

      it("reads no verdict for a rule it can't decide", () => {
        defineUpdate(
          "update:title",
          rule({
            new: {predicates: [{server: true}]},
            predicates: [{server: true}],
          }),
        );

        globalThis.Hologram.sync.model[DOCUMENT].verdicts = {
          "update:title": {reads: [], verdict: "v"},
        };

        LocalDatabase.actorEntityId = ALICE;

        LocalDatabase.putRow(DOCUMENT, {
          author_id: null,
          count: null,
          due_on: null,
          folder_id: null,
          held_at: null,
          id: DOC,
          priority: null,
          public: false,
          rating: null,
          released_on: null,
          stage: null,
          status: null,
          summary: null,
          title: null,
          $verdicts: {v: true},
        });

        assert.deepStrictEqual(
          can(alice, updateOf(Type.atom("title")), document()),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          asks(update, {title: Type.bitstring("x")}),
          Type.boolean(false),
        );
      });

      describe("a chain leading back to the changed row", () => {
        const folderRow = (overrides = {}) => ({
          archived: false,
          id: FOLDER_ID,
          kind: null,
          name: null,
          opened_on: null,
          parent_id: FOLDER_ID,
          ...overrides,
        });

        const defineFolderUpdate = (updateRule, readRules = []) => {
          defineModel({}, {"update:archived": [updateRule], read: readRules});

          const entry = globalThis.Hologram.sync.model[FOLDER];

          entry.constraints = {};
          entry.defaults = {};
          entry.frameworkFields = [];

          Model.reset();
        };

        const archives = (archived, entity) =>
          canChange(
            alice,
            update,
            entity,
            values({archived: Type.boolean(archived)}),
          );

        it("reads the row after the change on a path", () => {
          defineFolderUpdate(
            rule({
              new: {
                predicates: [
                  [{name: ["parent", "archived"], outer: 1}, "==", true],
                ],
              },
            }),
          );

          LocalDatabase.putRow(FOLDER, folderRow());

          assert.deepStrictEqual(
            archives(true, Model.box(FOLDER, folderRow())),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            archives(false, Model.box(FOLDER, folderRow())),
            Type.boolean(false),
          );
        });

        it("answers no for a reference on it naming a row this client doesn't hold", () => {
          defineFolderUpdate(
            rule({
              new: {
                predicates: [
                  {hasRole: [["parent", "owner"], FOLDER, ["viewer"]]},
                ],
              },
            }),
          );

          globalThis.Hologram.sync.model[FOLDER].relationships.owner = {
            toMany: false,
            type: FOLDER,
          };

          Model.reset();

          LocalDatabase.putRow(FOLDER, folderRow());

          LocalDatabase.putRow(
            GRANT,
            grantRow({entity_id: PARENT_ID, entity_type: FOLDER}),
          );

          const asked = () =>
            canChange(
              alice,
              updateOf(Type.atom("archived")),
              Model.box(FOLDER, {...folderRow(), owner_id: null}),
              values({owner_id: ref(PARENT_ID), parent_id: ref(FOLDER_ID)}),
            );

          assert.deepStrictEqual(asked(), Type.boolean(false));

          LocalDatabase.putRow(FOLDER, {...folderRow(), id: PARENT_ID});

          assert.deepStrictEqual(asked(), Type.boolean(true));
        });

        it("answers no when a hop back to the changed row reads a reference it can't vouch for", () => {
          defineFolderUpdate(
            rule({
              new: {
                predicates: [
                  [
                    {name: ["parent", "parent", "owner", "archived"], outer: 1},
                    "==",
                    false,
                  ],
                ],
              },
            }),
          );

          globalThis.Hologram.sync.model[FOLDER].relationships.owner = {
            toMany: false,
            type: FOLDER,
          };

          Model.reset();

          LocalDatabase.putRow(
            FOLDER,
            folderRow({id: PARENT_ID, parent_id: FOLDER_ID}),
          );

          assert.deepStrictEqual(
            canChange(
              alice,
              updateOf(Type.atom("archived")),
              Model.box(
                FOLDER,
                folderRow({owner_id: null, parent_id: PARENT_ID}),
              ),
              values({owner_id: ref(FOLDER_ID)}),
            ),
            Type.boolean(false),
          );
        });

        it("leaves a field no rule reads unread when a hop lands on it", () => {
          defineFolderUpdate(
            rule({
              new: {
                predicates: [
                  [{name: ["parent", "archived"], outer: 1}, "==", true],
                ],
              },
            }),
          );

          LocalDatabase.putRow(FOLDER, folderRow());

          const key = Type.atom("opened_on");
          const entity = Model.box(FOLDER, folderRow());

          const malformed = Type.mapPut(entity, key, Type.integer(5));

          assert.deepStrictEqual(archives(true, malformed), Type.boolean(true));
        });

        it("asks a delegated rule about the stored row", () => {
          defineFolderUpdate(
            rule({new: {predicates: [{can: ["read", ["parent"]]}]}}),
            [rule({predicates: [["archived", "==", false]]})],
          );

          const stored = folderRow({archived: true});

          LocalDatabase.putRow(FOLDER, stored);

          assert.deepStrictEqual(
            archives(false, Model.box(FOLDER, stored)),
            Type.boolean(false),
          );
        });
      });

      it("answers no for a quantifier over a derived set", () => {
        defineUpdate(
          "update:title",
          rule({
            new: {
              predicates: [
                {
                  filter: [],
                  quantifier: "any",
                  source: {name: ["folder", "recent_documents"], outer: 1},
                },
              ],
            },
          }),
        );

        putFolder(FOLDER_ID);

        assert.deepStrictEqual(
          asks(
            update,
            {title: Type.bitstring("x")},
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(false),
        );
      });

      it("answers no for a type the model doesn't carry", () => {
        defineModel();

        assert.deepStrictEqual(
          canChange(alice, update, entryless(), values({a: Type.integer(1)})),
          Type.boolean(false),
        );
      });

      it("reads no entry off the model object's prototype", () => {
        defineModel();

        const inherited = Type.map([
          [Type.atom("__meta__"), Model.emptyMetadata()],
          [Type.atom("__struct__"), Type.atom("constructor")],
        ]);

        assert.deepStrictEqual(
          canChange(alice, update, inherited, values({a: Type.integer(1)})),
          Type.boolean(false),
        );
      });

      it("refuses values of the wrong shape for a type the model doesn't carry", () => {
        defineModel();

        assertBoxedError(
          () => canChange(alice, update, entryless(), Type.integer(5)),
          "Hologram.MisuseError",
          "can? takes the values of a change as a keyword list or a map - got 5",
        );
      });

      it("refuses a field that isn't an atom for a type the model doesn't carry", () => {
        defineModel();

        const operation = Type.tuple([
          Type.atom("update"),
          Type.list([Type.atom("title"), Type.integer(1)]),
        ]);

        assertBoxedError(
          () =>
            canChange(
              alice,
              operation,
              entryless(),
              values({a: Type.integer(1)}),
            ),
          "Hologram.MisuseError",
          "unknown field 1 in {:update, [:title, 1]} for MyApp.Nothing - a field is named by an atom",
        );
      });

      it("refuses an operation that isn't an update for a type the model doesn't carry", () => {
        defineModel();

        const operation = Type.tuple([
          Type.atom("grant_role"),
          Type.atom("editor"),
        ]);

        assertBoxedError(
          () =>
            canChange(
              alice,
              operation,
              entryless(),
              values({a: Type.integer(1)}),
            ),
          "Hologram.MisuseError",
          "can? with values takes :update, the name of an allow :update line, or {:update, field} / {:update, fields} - got {:grant_role, :editor}",
        );
      });

      describe("a new reference to a row this client doesn't hold", () => {
        const named = rule({
          new: {predicates: [[{name: "folder_id", outer: 1}, "!=", null]]},
        });

        it("answers no, since the server reads a missing row's reference as stored", () => {
          defineUpdate("update:folder", named);

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}),
            Type.boolean(false),
          );
        });

        it("reads a reference to a held row as given", () => {
          defineUpdate("update:folder", named);
          putFolder(FOLDER_ID);

          assert.deepStrictEqual(
            asks(update, {folder_id: ref(FOLDER_ID)}),
            Type.boolean(true),
          );
        });

        it("reads the reference the row already stores as given", () => {
          defineUpdate("update:folder", named);

          assert.deepStrictEqual(
            asks(
              update,
              {folder_id: ref(FOLDER_ID)},
              document({folder_id: FOLDER_ID}),
            ),
            Type.boolean(true),
          );
        });
      });

      it("leaves a field the rule doesn't read unread", () => {
        defineUpdate("update:status", approving);

        const key = Type.atom("due_on");
        const entity = document();

        const malformed = Type.mapPut(entity, key, Type.integer(1));

        assert.deepStrictEqual(
          asks(update, {status: enumValue("published")}, malformed),
          Type.boolean(true),
        );
      });

      it("refuses a struct with no metadata", () => {
        defineUpdate("update:status", approving);

        const entity = document();
        const withoutMetadata = Type.mapDelete(entity, Type.atom("__meta__"));

        assertBoxedError(
          () => asks(update, {status: enumValue("published")}, withoutMetadata),
          "Hologram.MisuseError",
          `can? with values asks about a row as stored - ${DOCUMENT} "${DOC}" carries recorded changes, so its fields no longer hold the stored values`,
        );
      });

      it("refuses an improper field list as an unknown operation", () => {
        defineUpdate("update:status", approving);

        const operation = updateOf(
          Type.improperList([Type.atom("a"), Type.atom("b")]),
        );

        assertBoxedError(
          () => asks(operation, {status: enumValue("published")}),
          "Hologram.MisuseError",
          `unknown operation ${Interpreter.inspect(operation)} for ${DOCUMENT} - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}`,
        );
      });

      it("names a repeated unknown name once", () => {
        defineUpdate("update:status", approving);

        const repeated = Type.keywordList([
          [Type.atom("nope"), Type.integer(1)],
          [Type.atom("nope"), Type.integer(2)],
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), repeated),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: :nope`,
        );
      });

      it("reads a repeated struct key by its last value", () => {
        defineUpdate("update:status", approving);

        const repeated = Type.keywordList([
          [Type.atom("__struct__"), Type.atom("foo")],
          [Type.atom("__struct__"), Type.integer(1)],
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), repeated),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: :__struct__`,
        );
      });

      it("refuses an improper keyword list", () => {
        defineUpdate("update:status", approving);

        const improper = Type.improperList([
          Type.tuple([Type.atom("title"), Type.bitstring("x")]),
          Type.tuple([Type.atom("title"), Type.bitstring("y")]),
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), improper),
          "Hologram.MisuseError",
          `can? takes the values of a change as a keyword list or a map - got ${Interpreter.inspect(improper)}`,
        );
      });

      it("refuses empty values for a type the model doesn't carry", () => {
        defineModel();

        assertBoxedError(
          () => canChange(alice, update, entryless(), Type.keywordList([])),
          "Hologram.MisuseError",
          "invalid changes for MyApp.Nothing - at least one declared attribute or to-one relationship must be changed",
        );
      });

      it("refuses a key that isn't an atom for a type the model doesn't carry", () => {
        defineModel();

        assertBoxedError(
          () =>
            canChange(
              alice,
              update,
              entryless(),
              Type.map([[Type.integer(1), Type.integer(2)]]),
            ),
          "Hologram.MisuseError",
          "invalid changes for MyApp.Nothing - only declared attributes and to-one relationships can be updated: 1",
        );
      });

      it("refuses a role grant", () => {
        defineModel();

        const grant = Model.box(GRANT, grantRow({role: "viewer"}));

        assertBoxedError(
          () =>
            canChange(alice, update, grant, values({role: enumValue("owner")})),
          "Hologram.MisuseError",
          `cannot update ${GRANT} - a role grant is never changed in place, revoke the role and grant the new one instead`,
        );
      });

      it("orders keys equal as numbers by their printed text", () => {
        defineUpdate("update:status", approving);

        const mixed = Type.map([
          [Type.integer(1), Type.atom("b")],
          [Type.float(1.0), Type.atom("a")],
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), mixed),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: 1, 1.0`,
        );
      });

      it("names a map key by its printed text among the refused keys", () => {
        defineUpdate("update:status", approving);

        const mixed = Type.map([
          [Type.map([]), Type.integer(1)],
          [Type.atom("nope"), Type.integer(2)],
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), mixed),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: %{}, :nope`,
        );
      });

      it("refuses a key of a type the runtime can't order", () => {
        defineUpdate("update:status", approving);

        const mapKeyed = Type.map([[Type.map([]), Type.integer(1)]]);

        assertBoxedError(
          () => canChange(alice, update, document(), mapKeyed),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: %{}`,
        );
      });

      it("names refused keys in the order of their printed text", () => {
        defineUpdate("update:status", approving);

        const mixed = Type.map([
          [Type.atom("nope"), Type.integer(1)],
          [Type.integer(2), Type.integer(3)],
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), mixed),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: 2, :nope`,
        );
      });

      it("names a key that isn't an atom beside an unknown name", () => {
        defineUpdate("update:status", approving);

        const mixed = Type.map([
          [Type.bitstring("x"), Type.integer(1)],
          [Type.atom("nope"), Type.integer(2)],
        ]);

        assertBoxedError(
          () => canChange(alice, update, document(), mixed),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: "x", :nope`,
        );
      });

      it("refuses a row carrying recorded changes", () => {
        defineUpdate("update:status", approving);

        const metadata = Type.map([
          [
            Type.atom("attribute_ops"),
            Type.map([
              [
                Type.atom("status"),
                Type.tuple([Type.atom("put"), enumValue("review")]),
              ],
            ]),
          ],
          [Type.atom("relationship_ops"), Type.map([])],
        ]);

        const key = Type.atom("__meta__");
        const entity = document();

        const changed = Type.mapPut(entity, key, metadata);

        assertBoxedError(
          () => asks(update, {status: enumValue("published")}, changed),
          "Hologram.MisuseError",
          `can? with values asks about a row as stored - ${DOCUMENT} "${DOC}" carries recorded changes, so its fields no longer hold the stored values`,
        );
      });

      it("refuses values that are neither a keyword list nor a map", () => {
        defineUpdate("update:status", approving);

        assertBoxedError(
          () =>
            canChange(alice, update, document(), Type.list([Type.integer(1)])),
          "Hologram.MisuseError",
          "can? takes the values of a change as a keyword list or a map - got [1]",
        );
      });

      it("refuses a value name an update can't set", () => {
        defineUpdate("update:status", approving);

        assertBoxedError(
          () => asks(update, {nope: Type.integer(1)}),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - only declared attributes and to-one relationships can be updated: :nope`,
        );
      });

      it("refuses empty values", () => {
        defineUpdate("update:status", approving);

        assertBoxedError(
          () => asks(update, {}),
          "Hologram.MisuseError",
          `invalid changes for ${DOCUMENT} - at least one declared attribute or to-one relationship must be changed`,
        );
      });

      describe("an update name a refresh of the rules removed", () => {
        const archive = Type.atom("archive");
        const published = {status: enumValue("published")};

        const refreshed = (policy) => {
          const {derived, inverses} = globalThis.Hologram.sync.model[DOCUMENT];

          Model.replaceRules({
            [DOCUMENT]: {
              derived,
              inverses,
              operations: Object.keys(policy),
              policy,
              updateNames: [],
              verdicts: {},
            },
          });
        };

        it("answers no, as can?/3 does", () => {
          defineUpdate("archive", approving);
          refreshed({});

          assert.deepStrictEqual(asks(archive, published), Type.boolean(false));
          assert.deepStrictEqual(
            can(alice, archive, document()),
            Type.boolean(false),
          );
        });

        it("answers no when the name now belongs to another operation", () => {
          defineUpdate("archive", approving);
          refreshed({archive: [rule()]});

          assert.deepStrictEqual(asks(archive, published), Type.boolean(false));
        });

        it("still refuses a name that was never an update", () => {
          defineUpdate("archive", approving);
          refreshed({read: [rule()]});

          assertBoxedError(
            () => asks(Type.atom("read"), published),
            "Hologram.MisuseError",
            "can? with values takes :update, the name of an allow :update line, or {:update, field} / {:update, fields} - got :read",
          );
        });

        it("answers by its rules when a later refresh brings it back", () => {
          defineUpdate("archive", approving);
          refreshed({});

          Model.replaceRules({
            [DOCUMENT]: {
              derived: {},
              inverses: {},
              operations: ["archive"],
              policy: {archive: [approving]},
              updateNames: ["archive"],
              verdicts: {},
            },
          });

          assert.deepStrictEqual(asks(archive, published), Type.boolean(true));
        });
      });

      it("refuses an operation that isn't an update", () => {
        defineUpdate("update:status", approving);

        assertBoxedError(
          () => asks(Type.atom("read"), {status: enumValue("published")}),
          "Hologram.MisuseError",
          "can? with values takes :update, the name of an allow :update line, or {:update, field} / {:update, fields} - got :read",
        );
      });

      it("refuses a role operation", () => {
        defineUpdate("update:status", approving);

        const operation = Type.tuple([
          Type.atom("grant_role"),
          Type.atom("editor"),
        ]);

        assertBoxedError(
          () => asks(operation, {status: enumValue("published")}),
          "Hologram.MisuseError",
          "can? with values takes :update, the name of an allow :update line, or {:update, field} / {:update, fields} - got {:grant_role, :editor}",
        );
      });
    });

    describe("a quantifier's condition holding the build's marker", () => {
      it("answers a visitor without reading the marker as a clause naming somebody", () => {
        defineModel({
          read: [
            rule({
              predicates: [
                {
                  filter: [{server: true}],
                  quantifier: "none",
                  source: ["tags"],
                },
              ],
            }),
          ],
        });

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document()),
          Type.boolean(false),
        );
      });
    });

    // Cases this side alone has: no client holds a server-only attribute's value - a struct holds its
    // sentinel and a held row nothing at all - so a rule reading one never decides on it, wherever the
    // rule reads it, and only the server's verdict on the operation answers it.
    describe("server-only attributes", () => {
      const KEY = "read:00112233aabbccdd";

      const defineServerOnlyModel = (policy, folderPolicy) => {
        defineModel(policy, folderPolicy);

        const model = globalThis.Hologram.sync.model;

        Object.assign(model[FOLDER].attributes, {
          secret: "boolean",
          secret_on: "date",
        });

        model[FOLDER].serverOnly = ["secret", "secret_on"];

        model[DOCUMENT].attributes.code = "string";
        model[DOCUMENT].serverOnly = ["code"];

        model[DOCUMENT].verdicts = {read: {reads: [FOLDER], verdict: KEY}};
        model[FOLDER].verdicts = {
          read: {reads: [DOCUMENT, FOLDER], verdict: KEY},
        };

        Model.reset();
      };

      const putFolder = (overrides = {}) =>
        LocalDatabase.putRow(FOLDER, {
          archived: false,
          id: FOLDER_ID,
          kind: null,
          name: null,
          parent_id: null,
          ...overrides,
        });

      const putDocument = (overrides = {}) =>
        LocalDatabase.putRow(DOCUMENT, {
          author_id: null,
          folder_id: FOLDER_ID,
          id: DOC,
          public: false,
          title: null,
          ...overrides,
        });

      // The held folder, boxed the way a page holds a synced row - with the sentinel in place of each
      // server-only attribute.
      const heldFolder = () =>
        Model.box(FOLDER, LocalDatabase.getRow(FOLDER, FOLDER_ID));

      const folderReads = (predicates, folderRow = {}) => {
        defineServerOnlyModel({}, {read: [rule({predicates})]});
        putFolder(folderRow);

        return can(Type.nil(), Type.atom("read"), heldFolder());
      };

      const documentReads = (predicates) => {
        defineServerOnlyModel({read: [rule({predicates})]});
        putFolder();

        return can(
          Type.nil(),
          Type.atom("read"),
          document({folder_id: FOLDER_ID}),
        );
      };

      const serverOnlyMarker = {server: true};

      afterEach(() => {
        LocalDatabase.actorKey = null;
        LocalDatabase.actorEntityId = null;
      });

      it("grants nothing on a comparison with a server-only attribute", () => {
        assert.deepStrictEqual(
          folderReads([["secret", "!=", true]]),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          folderReads([["secret", "==", true]]),
          Type.boolean(false),
        );
      });

      it("grants nothing on a server-only date, and doesn't raise", () => {
        assert.deepStrictEqual(
          folderReads([["secret_on", "!=", null]]),
          Type.boolean(false),
        );
      });

      it("grants through an alternative that reads no server-only attribute", () => {
        const predicates = [
          {or: [[["secret", "!=", true]], [["name", "==", "Plans"]]]},
        ];

        assert.deepStrictEqual(
          folderReads(predicates, {name: "Notes"}),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          folderReads(predicates, {name: "Plans"}),
          Type.boolean(true),
        );
      });

      it("grants nothing on a path to a server-only attribute of a held row", () => {
        assert.deepStrictEqual(
          documentReads([[["folder", "secret"], "!=", true]]),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          documentReads([[["folder", "secret"], "==", null]]),
          Type.boolean(false),
        );
      });

      // A path through an empty reference reads nil on both tiers, whatever the attribute it ends at.
      it("decides a path to a server-only attribute through an empty reference", () => {
        defineServerOnlyModel({
          read: [rule({predicates: [[["folder", "secret"], "==", null]]})],
        });

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({folder_id: null})),
          Type.boolean(true),
        );
      });

      it("grants nothing on an operand naming a server-only attribute", () => {
        assert.deepStrictEqual(
          folderReads([["name", "==", {attribute: "secret"}]], {name: "Plans"}),
          Type.boolean(false),
        );
      });

      describe("in a quantifier's condition", () => {
        const anyCode = {
          filter: [["code", "==", "draft"]],
          quantifier: "any",
          source: ["documents"],
        };

        it("grants nothing on a held row's server-only attribute", () => {
          putDocument();

          assert.deepStrictEqual(folderReads([anyCode]), Type.boolean(false));
        });

        it("grants nothing on the server-only attribute of the row above", () => {
          const predicates = [
            {
              filter: [
                ["title", "==", {attribute: {name: "secret", outer: 1}}],
              ],
              quantifier: "any",
              source: ["documents"],
            },
          ];

          putDocument({title: "Plans"});

          assert.deepStrictEqual(folderReads(predicates), Type.boolean(false));
        });

        // The held rows leave it open, so the server's verdict answers.
        it("answers from the verdict", () => {
          const verdictReads = (verdict) => {
            putDocument();

            return folderReads([anyCode], {
              $verdicts: {[KEY]: verdict},
            });
          };

          assert.deepStrictEqual(verdictReads(true), Type.boolean(true));
          assert.deepStrictEqual(verdictReads(false), Type.boolean(false));
        });

        // The shape the build sends: what the condition compares stays off the bundle, and each held
        // row reads the marker as unknown.
        describe("as the build's marker", () => {
          const anyMarker = (filter) => ({
            filter,
            quantifier: "any",
            source: ["documents"],
          });

          it("answers from the verdict", () => {
            const verdictReads = (verdicts) => {
              putDocument();

              return folderReads([anyMarker([serverOnlyMarker])], verdicts);
            };

            assert.deepStrictEqual(
              verdictReads({$verdicts: {[KEY]: true}}),
              Type.boolean(true),
            );

            assert.deepStrictEqual(
              verdictReads({$verdicts: {[KEY]: false}}),
              Type.boolean(false),
            );

            assert.deepStrictEqual(verdictReads(), Type.boolean(false));
          });

          it("answers from the verdict in a nested quantifier's condition", () => {
            const predicates = [
              {
                filter: [
                  {
                    filter: [serverOnlyMarker],
                    quantifier: "any",
                    source: {name: ["documents"], outer: 1},
                  },
                ],
                quantifier: "any",
                source: ["documents"],
              },
            ];

            putDocument();

            assert.deepStrictEqual(
              folderReads(predicates, {$verdicts: {[KEY]: true}}),
              Type.boolean(true),
            );

            assert.deepStrictEqual(
              folderReads(predicates),
              Type.boolean(false),
            );
          });

          it("grants on a held row through an alternative reading no server-only attribute", () => {
            const predicates = [
              anyMarker([
                {or: [[["title", "==", "Plans"]], [serverOnlyMarker]]},
              ]),
            ];

            putDocument({title: "Notes"});

            assert.deepStrictEqual(
              folderReads(predicates),
              Type.boolean(false),
            );

            putDocument({title: "Plans"});

            assert.deepStrictEqual(folderReads(predicates), Type.boolean(true));
          });
        });
      });

      describe("in a predicate the build sends as a marker", () => {
        it("grants on a true verdict", () => {
          assert.deepStrictEqual(
            folderReads([serverOnlyMarker], {$verdicts: {[KEY]: true}}),
            Type.boolean(true),
          );
        });

        it("grants nothing on a false verdict", () => {
          assert.deepStrictEqual(
            folderReads([serverOnlyMarker], {$verdicts: {[KEY]: false}}),
            Type.boolean(false),
          );
        });

        it("grants nothing on a row the server sent with no verdicts", () => {
          assert.deepStrictEqual(
            folderReads([serverOnlyMarker]),
            Type.boolean(false),
          );
        });

        // The server worked the verdict out for the session's user.
        it("grants nothing on the session user's verdict asked about another user", () => {
          LocalDatabase.actorKey = ALICE;
          LocalDatabase.actorEntityId = ALICE;

          defineServerOnlyModel(
            {},
            {read: [rule({predicates: [serverOnlyMarker]})]},
          );
          putFolder({$verdicts: {[KEY]: true}});

          assert.deepStrictEqual(
            can(Type.bitstring(BOB), Type.atom("read"), heldFolder()),
            Type.boolean(false),
          );
        });

        // The server worked the verdict out over the row as stored, and a struct changed in an action
        // may not be that row - a server-only attribute holding a value in its sentinel's place
        // included.
        it("grants nothing on a struct whose stored fields differ from the row's", () => {
          const changedReads = (name, value) => {
            defineServerOnlyModel(
              {},
              {read: [rule({predicates: [serverOnlyMarker]})]},
            );

            putFolder({$verdicts: {[KEY]: true}});

            const entity = Type.mapPut(heldFolder(), Type.atom(name), value);

            return can(Type.nil(), Type.atom("read"), entity);
          };

          assert.deepStrictEqual(
            changedReads("name", Type.bitstring("Renamed")),
            Type.boolean(false),
          );

          assert.deepStrictEqual(
            changedReads("secret", Type.boolean(true)),
            Type.boolean(false),
          );
        });

        // A rule delegating to the folder's read rule asks it about the held folder, whose own
        // verdict answers.
        it("answers a delegation to it from the related row's verdict", () => {
          const delegates = (verdict) => {
            defineServerOnlyModel(
              {update: [rule({via: ["read", ["folder"]]})]},
              {read: [rule({predicates: [serverOnlyMarker]})]},
            );

            putFolder({$verdicts: {[KEY]: verdict}});

            return can(
              Type.nil(),
              Type.atom("update"),
              document({folder_id: FOLDER_ID}),
            );
          };

          assert.deepStrictEqual(delegates(true), Type.boolean(true));
          assert.deepStrictEqual(delegates(false), Type.boolean(false));
        });
      });
    });

    // Cases this side alone has: the server orders a string by its sort key wherever it compares one,
    // and a client orders a row's string by the key filed beside it.
    describe("derived fields over the entity's own fields", () => {
      it("orders a string inside a definition by its sort key", () => {
        defineModel({read: [rule({predicates: [["late", "==", true]]})]});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({title: "apple"})),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), document({title: "cherry"})),
          Type.boolean(true),
        );
      });

      it("orders a string inside a delegated row's definition by its sort key", () => {
        defineModel(
          {read: [rule({via: ["read", ["folder"]]})]},
          {read: [rule({predicates: [["late", "==", true]]})]},
        );

        const entity = document({folder_id: FOLDER_ID});

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "apple"});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), entity),
          Type.boolean(false),
        );

        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, name: "cherry"});

        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), entity),
          Type.boolean(true),
        );
      });
    });

    // Cases this side alone has: a rule carries a big integer as JSON, and JavaScript holds it as a
    // BigInt beside the Numbers it compares with.
    describe("big integers", () => {
      const reads = (rules, entity) => {
        defineModel({read: rules});

        return can(Type.nil(), Type.atom("read"), entity);
      };

      it("compares a big integer with a float the way the database does", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["rating", "==", 9007199254740993n]]})],
            document({rating: 9007199254740992}),
          ),
          Type.boolean(true),
        );
      });

      it("tells two big neighbours apart", () => {
        const rules = [
          rule({predicates: [["count", "==", 9007199254740992n]]}),
        ];

        assert.deepStrictEqual(
          reads(rules, document({count: 9007199254740993n})),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(rules, document({count: 9007199254740992n})),
          Type.boolean(true),
        );
      });

      it("widens a big integer a float derived field reads", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count_ratio", "==", 9007199254740992n]]})],
            document({count: 9007199254740993n}),
          ),
          Type.boolean(true),
        );
      });

      it("widens a big integer a float derived field reads on a related row", () => {
        LocalDatabase.putRow(FOLDER, {id: FOLDER_ID, size: 9007199254740993n});

        assert.deepStrictEqual(
          reads(
            [
              rule({
                predicates: [
                  [["folder", "size_ratio"], "==", 9007199254740992n],
                ],
              }),
            ],
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(true),
        );
      });

      it("reads a rule's big integer literal as the integer it stands for", () => {
        const literal = {$integer: "9007199254740993"};

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "==", literal]]})],
            document({count: 5}),
          ),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["count", "<", literal]]})],
            document({count: 5}),
          ),
          Type.boolean(true),
        );
      });

      it("compares an integer no column can hold with a float exactly", () => {
        assert.deepStrictEqual(
          reads(
            [rule({predicates: [["rating", "==", 18446744073709551617n]]})],
            document({rating: 18446744073709551616}),
          ),
          Type.boolean(false),
        );
      });
    });

    // A case this side alone has - the reference always holds every type. An entry absent from a
    // build is a type declaring NO policy (the build ships an entry for every policied type, whether
    // a page reaches it or not), and a policy-less type is denied by the server's own default - so
    // no is the server's answer, not a fallback. Such a type carries no allow line name and no role
    // either, so an ask naming one raises as the server's does, and so does an update list naming no
    // field. An update naming a field answers no, since telling an unknown field from a real one
    // takes the entry.
    describe("a type the model does not carry", () => {
      const unmodelled = Type.map([
        [Type.atom("__struct__"), Type.alias("MyApp.Unpolicied")],
        [Type.atom("id"), Type.bitstring(DOC)],
      ]);

      it("denies a framework operation", () => {
        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("read"), unmodelled),
          Type.boolean(false),
        );
      });

      // Such a type may be a job type, which the server denies, and telling one takes the entry.
      it("denies an operation of job types alone", () => {
        assert.deepStrictEqual(
          can(Type.nil(), Type.atom("cancel"), unmodelled),
          Type.boolean(false),
        );
      });

      it("denies an update ask naming a field", () => {
        assert.deepStrictEqual(
          can(Type.nil(), updateOf(Type.atom("title")), unmodelled),
          Type.boolean(false),
        );
      });

      it("denies an update ask naming a list of fields", () => {
        assert.deepStrictEqual(
          can(
            Type.nil(),
            updateOf(Type.list([Type.atom("title")])),
            unmodelled,
          ),
          Type.boolean(false),
        );
      });

      it("raises on an update list naming no field", () => {
        assertBoxedError(
          () => can(Type.nil(), updateOf(Type.list([])), unmodelled),
          "Hologram.MisuseError",
          "unknown operation {:update, []} for MyApp.Unpolicied - {:update, fields} names at least one field",
        );
      });

      it("raises on a name no allow line carries", () => {
        assertBoxedError(
          () => can(Type.nil(), Type.atom("publish"), unmodelled),
          "Hologram.MisuseError",
          "unknown operation :publish for MyApp.Unpolicied - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry no name",
        );
      });

      it("raises on a grant lifecycle tuple naming a role", () => {
        assertBoxedError(
          () =>
            can(
              Type.nil(),
              Type.tuple([Type.atom("grant_role"), Type.atom("editor")]),
              unmodelled,
            ),
          "Hologram.MisuseError",
          "unknown role :editor in {:grant_role, :editor} for MyApp.Unpolicied - it declares no role",
        );
      });

      it("raises on a revoke lifecycle tuple naming a role", () => {
        assertBoxedError(
          () =>
            can(
              Type.nil(),
              Type.tuple([Type.atom("revoke_role"), Type.atom("editor")]),
              unmodelled,
            ),
          "Hologram.MisuseError",
          "unknown role :editor in {:revoke_role, :editor} for MyApp.Unpolicied - it declares no role",
        );
      });

      it("raises on a tuple naming no operation", () => {
        assertBoxedError(
          () =>
            can(
              Type.nil(),
              Type.tuple([Type.atom("publish"), Type.atom("editor")]),
              unmodelled,
            ),
          "Hologram.MisuseError",
          "unknown operation {:publish, :editor} for MyApp.Unpolicied - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}",
        );
      });
    });

    // Cases this side alone has - the reference takes the operation as a term and keys the policy
    // map by it, while this side has to spell the key the build baked it under.
    describe("the operation's key", () => {
      it("asks by the bare key for the bare grant lifecycle operation", () => {
        defineModel({grant_role: [rule({to: [["own", ["editor"]]]})]});

        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: DOC,
            entity_type: DOCUMENT,
            role: "editor",
          }),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("grant_role"), document()),
          Type.boolean(true),
        );
      });

      it("raises on a tuple naming several roles", () => {
        const operation = Type.tuple([
          Type.atom("grant_role"),
          Type.list([Type.atom("editor"), Type.atom("viewer")]),
        ]);

        assertBoxedError(
          () => can(Type.bitstring(ALICE), operation, document()),
          "Hologram.MisuseError",
          "can? asks about one role - {:grant_role, [:editor, :viewer]} names several",
        );
      });

      it("raises on a tuple that is not a pair", () => {
        const operation = Type.tuple([
          Type.atom("grant_role"),
          Type.atom("editor"),
          Type.atom("extra"),
        ]);

        assertBoxedError(
          () => can(Type.bitstring(ALICE), operation, document()),
          "Hologram.MisuseError",
          "can? takes an operation atom, a {:grant_role, role} / {:revoke_role, role} tuple or an {:update, field} / {:update, fields} tuple",
        );
      });

      it("raises on an operation that is neither an atom nor a role tuple", () => {
        const operation = Type.tuple([
          Type.atom("grant_role"),
          Type.bitstring("viewer"),
        ]);

        assertBoxedError(
          () => can(Type.bitstring(ALICE), operation, document()),
          "Hologram.MisuseError",
          "can? takes an operation atom, a {:grant_role, role} / {:revoke_role, role} tuple or an {:update, field} / {:update, fields} tuple",
        );
      });
    });

    // IMPORTANT!
    // The messages here are the server's, pinned by the same-named cases in describe "can?/3" of
    // test/elixir/hologram/auth_test.exs and in describe "validate_operation!/2" of
    // test/elixir/hologram/policy_test.exs. Always update both together.
    describe("an operation nothing declares", () => {
      it("answers a declared operation from its rules", () => {
        defineModel({archive: [rule()]});

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("archive"), document()),
          Type.boolean(true),
        );
      });

      // The baked policy is a plain object, so a name spelled like one of Object.prototype's
      // properties must read no rules rather than the property.
      it("answers no for a carried name the policy bakes no rules under", () => {
        defineModel({});
        globalThis.Hologram.sync.model[DOCUMENT].operations.push("constructor");

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("constructor"), document()),
          Type.boolean(false),
        );
      });

      it("answers no for a delegation asking a name the related policy bakes no rules under", () => {
        defineModel({read: [rule({via: ["constructor", ["folder"]]})]});

        LocalDatabase.putRow(FOLDER, {archived: false, id: FOLDER_ID});

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            Type.atom("read"),
            document({folder_id: FOLDER_ID}),
          ),
          Type.boolean(false),
        );
      });

      // A named line is baked under its name as well as its operation, the build keeping the name's
      // own rules apart from the operation's other lines.
      it("answers a name by its own rules alone", () => {
        defineModel({
          archive: [rule({predicates: [["public", "==", true]]})],
          update: [rule({predicates: [["public", "==", true]]}), rule()],
        });

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("update"), document()),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("archive"), document()),
          Type.boolean(false),
        );
      });

      // A field-limited line is baked under update:<field> for each field it covers, and a field is
      // answered by those rules and the ones covering the whole row - never by the bare update key
      // alone.
      it("answers a field through the field-limited lines covering it", () => {
        defineModel({
          "update:title": [rule({predicates: [["public", "==", false]]})],
        });

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), updateOf(Type.atom("title")), document()),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            updateOf(Type.atom("summary")),
            document(),
          ),
          Type.boolean(false),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("update"), document()),
          Type.boolean(false),
        );
      });

      it("answers a field through the lines covering the whole row", () => {
        defineModel({update: [rule({predicates: [["public", "==", true]]})]});

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            updateOf(Type.atom("folder")),
            document({public: true}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), updateOf(Type.atom("folder")), document()),
          Type.boolean(false),
        );
      });

      it("answers a list of fields through field-limited and whole-row lines together", () => {
        defineModel({
          "update:title": [rule()],
          update: [rule({predicates: [["public", "==", true]]})],
        });

        const fields = updateOf(
          Type.list([Type.atom("title"), Type.atom("summary")]),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), fields, document({public: true})),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), fields, document()),
          Type.boolean(false),
        );
      });

      it("answers a list of fields when some holding line covers each", () => {
        defineModel({
          "update:summary": [rule({predicates: [["public", "==", true]]})],
          "update:title": [rule()],
        });

        const fields = (...names) =>
          updateOf(Type.list(names.map((name) => Type.atom(name))));

        assert.deepStrictEqual(
          can(
            Type.bitstring(ALICE),
            fields("title", "summary"),
            document({public: true}),
          ),
          Type.boolean(true),
        );

        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), fields("title", "summary"), document()),
          Type.boolean(false),
        );
      });

      it("raises on a field no update of the entity type sets", () => {
        assertBoxedError(
          () =>
            can(
              Type.bitstring(ALICE),
              updateOf(Type.atom("folder_id")),
              document(),
            ),
          "Hologram.MisuseError",
          "unknown field :folder_id in {:update, :folder_id} for MyApp.Document - the fields an update sets are :author_id, :count, :due_on, :folder, :held_at, :priority, :public, :rating, :released_on, :stage, :status, :summary, :tags, :title",
        );
      });

      it("raises on a list of fields naming one that is not an atom", () => {
        assertBoxedError(
          () =>
            can(
              Type.bitstring(ALICE),
              updateOf(Type.list([Type.integer(1), Type.atom("title")])),
              document(),
            ),
          "Hologram.MisuseError",
          "unknown field 1 in {:update, [1, :title]} for MyApp.Document - the fields an update sets are :author_id, :count, :due_on, :folder, :held_at, :priority, :public, :rating, :released_on, :stage, :status, :summary, :tags, :title",
        );
      });

      it("raises on an update tuple naming a field that is not an atom", () => {
        assertBoxedError(
          () =>
            can(
              Type.bitstring(ALICE),
              updateOf(Type.bitstring("title")),
              document(),
            ),
          "Hologram.MisuseError",
          SHAPE_MESSAGE,
        );
      });

      it("raises on an improper list of fields", () => {
        assertBoxedError(
          () =>
            can(
              Type.bitstring(ALICE),
              updateOf(
                Type.improperList([Type.atom("title"), Type.atom("summary")]),
              ),
              document(),
            ),
          "Hologram.MisuseError",
          SHAPE_MESSAGE,
        );
      });

      it("raises on an update list naming no field", () => {
        assertBoxedError(
          () => can(Type.bitstring(ALICE), updateOf(Type.list([])), document()),
          "Hologram.MisuseError",
          "unknown operation {:update, []} for MyApp.Document - {:update, fields} names at least one field",
        );
      });

      it("raises on a list in a tuple naming no grant lifecycle operation", () => {
        const operation = Type.tuple([
          Type.atom("delete"),
          Type.list([Type.atom("public")]),
        ]);

        assertBoxedError(
          () => can(Type.bitstring(ALICE), operation, document()),
          "Hologram.MisuseError",
          SHAPE_MESSAGE,
        );
      });

      describe("cancelling a job", () => {
        const JOB = "MyApp.Jobs.Export";

        const defineJob = (policy) => {
          globalThis.Hologram.sync.model[JOB] = {
            attributes: {actor_kind: "enum", id: "id", status: "enum"},
            enumValues: {
              actor_kind: ["user", "visitor", "server"],
              status: ["queued", "running", "done", "failed", "cancelled"],
            },
            expandedRoles: {},
            frameworkFields: ["actor", "actor_id", "actor_kind", "status"],
            operations: [
              "cancel",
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
            serverOnly: [],
          };

          Model.reset();
        };

        const job = () =>
          Model.box(JOB, {
            actor_id: ALICE,
            actor_kind: "user",
            id: DOC,
            status: "queued",
          });

        it("answers by the job type's cancel lines", () => {
          defineJob({
            cancel: [rule({predicates: [["actor_id", "==", {actor: true}]]})],
          });

          const cancel = Type.atom("cancel");

          assert.deepStrictEqual(
            can(Type.bitstring(ALICE), cancel, job()),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            can(Type.bitstring(BOB), cancel, job()),
            Type.boolean(false),
          );

          assert.deepStrictEqual(
            can(Type.nil(), cancel, job()),
            Type.boolean(false),
          );
        });

        it("answers no for a job type declaring no cancel line", () => {
          defineJob({read: [rule()]});

          assert.deepStrictEqual(
            can(Type.bitstring(ALICE), Type.atom("cancel"), job()),
            Type.boolean(false),
          );
        });

        it("raises for an entity that is not a job", () => {
          assertBoxedError(
            () => can(Type.bitstring(ALICE), Type.atom("cancel"), document()),
            "Hologram.MisuseError",
            "unknown operation :cancel for MyApp.Document - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry the name :archive",
          );
        });
      });

      it("denies a framework operation the type declares no rule for", () => {
        assert.deepStrictEqual(
          can(Type.bitstring(ALICE), Type.atom("update"), document()),
          Type.boolean(false),
        );
      });

      it("raises on an operation the entity type declares no rule for", () => {
        assertBoxedError(
          () => can(Type.bitstring(ALICE), Type.atom("transfer"), document()),
          "Hologram.MisuseError",
          "unknown operation :transfer for MyApp.Document - the framework's operations are :create, :delete, :grant_role, :read, :read_roles, :revoke_role and :update, and its allow lines carry the name :archive",
        );
      });

      it("raises on a tuple whose name is not a grant lifecycle operation", () => {
        const operation = Type.tuple([
          Type.atom("publish"),
          Type.atom("editor"),
        ]);

        assertBoxedError(
          () => can(Type.bitstring(ALICE), operation, document()),
          "Hologram.MisuseError",
          "unknown operation {:publish, :editor} for MyApp.Document - the operation tuples are {:grant_role, role}, {:revoke_role, role}, {:update, field} and {:update, fields}",
        );
      });

      it("raises on a grant lifecycle operation naming a role the entity type does not declare", () => {
        const operation = Type.tuple([
          Type.atom("grant_role"),
          Type.atom("editr"),
        ]);

        assertBoxedError(
          () => can(Type.bitstring(ALICE), operation, document()),
          "Hologram.MisuseError",
          "unknown role :editr in {:grant_role, :editr} for MyApp.Document - declared roles are: :editor, :owner, :viewer",
        );
      });
    });

    // A session's user id may be any string, integer or atom, and one that names no user entity is
    // anonymous to the rules - as somebody holding nothing, an inequality on the acting user would
    // grant it every row it doesn't own. The server answers the same ids the same way, in describe
    // "can?/3" of test/elixir/hologram/auth_test.exs. Always update both together.
    describe("a user id in a spelling Hologram doesn't generate", () => {
      const policy = {
        read: [
          rule({predicates: [["author_id", "!=", {actor: true}]]}),
          rule({predicates: [["public", "==", true]]}),
        ],
      };

      for (const userId of [
        Type.bitstring("018f4571-a1b2-7c3d-8e4f-000000000001"),
        Type.bitstring("02wSyz8E9khZO7aC2RayBN\n"),
        Type.bitstring("7n42DGM5Tflk9n8mt7Fhc8"),
        Type.bitstring("user_id_1"),
        Type.integer(7),
        Type.boolean(false),
        Type.atom("admin"),
      ]) {
        it(`answers ${Interpreter.inspect(userId)} as an anonymous session`, () => {
          defineModel(policy);

          assert.deepStrictEqual(
            can(Type.bitstring(ALICE), Type.atom("read"), document()),
            Type.boolean(true),
          );

          assert.deepStrictEqual(
            can(userId, Type.atom("read"), document()),
            Type.boolean(false),
          );

          assert.deepStrictEqual(
            can(userId, Type.atom("read"), document({public: true})),
            Type.boolean(true),
          );
        });
      }

      it("answers a user struct whose id is in such a spelling as an anonymous session", () => {
        defineModel(policy);

        const user = Type.struct(USER, [
          [
            Type.atom("id"),
            Type.bitstring("018F4571-A1B2-7C3D-8E4F-000000000001"),
          ],
        ]);

        assert.deepStrictEqual(
          can(user, Type.atom("read"), document()),
          Type.boolean(false),
        );
      });

      it("answers a user struct with no id as an anonymous session", () => {
        defineModel(policy);

        const visitor = Type.struct(USER, [[Type.atom("id"), Type.nil()]]);

        assert.deepStrictEqual(
          can(visitor, Type.atom("read"), document()),
          Type.boolean(false),
        );
      });
    });

    // Mirrors describe "has_role?/2" in test/elixir/hologram/auth_test.exs case for case where the
    // browser can, the refusal sentences string for string. Always update both together.
    describe("has_role?/2", () => {
      const hasRole = Elixir_Hologram_Auth["has_role?/2"];

      beforeEach(() => {
        defineModel({}, {}, {[ADMIN]: [ADMIN], [SUPPORT]: [ADMIN, SUPPORT]});
      });

      it("holds a global role", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN}));

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.alias(ADMIN)),
          Type.boolean(true),
        );
      });

      it("holds the global role an extending module reaches", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN}));

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.alias(SUPPORT)),
          Type.boolean(true),
        );
      });

      it("does not hold a global role that extends the held one", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: SUPPORT}));

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.alias(ADMIN)),
          Type.boolean(false),
        );
      });

      it("does not hold a global role granted to another user", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN, user_id: BOB}));

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.alias(ADMIN)),
          Type.boolean(false),
        );
      });

      it("does not hold a global role from a role held on an entity type", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_type: DOCUMENT, role: ADMIN}),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.alias(ADMIN)),
          Type.boolean(false),
        );
      });

      it("takes the user entity", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN}));

        assert.deepStrictEqual(
          hasRole(
            Type.struct(USER, [[Type.atom("id"), Type.bitstring(ALICE)]]),
            Type.alias(ADMIN),
          ),
          Type.boolean(true),
        );
      });

      it("answers false for an anonymous session", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN}));

        assert.deepStrictEqual(
          hasRole(Type.nil(), Type.alias(ADMIN)),
          Type.boolean(false),
        );
      });

      it("answers false for an id the framework never generated", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN}));

        assert.deepStrictEqual(
          hasRole(Type.bitstring("not-an-id"), Type.alias(ADMIN)),
          Type.boolean(false),
        );
      });

      it("raises on a module that is not a global role", () => {
        assertBoxedError(
          () =>
            hasRole(Type.bitstring(ALICE), Type.alias("MyApp.Roles.Nobody")),
          "Hologram.MisuseError",
          "unknown global role MyApp.Roles.Nobody - defined global roles are: MyApp.Roles.Admin, MyApp.Roles.Support",
        );
      });

      // The baked roles are a plain object, so an alias spelled like one of Object.prototype's
      // properties is no role.
      it("raises on an alias named like a prototype property", () => {
        LocalDatabase.putRow(GRANT, grantRow({role: ADMIN}));

        assertBoxedError(
          () => hasRole(Type.bitstring(ALICE), Type.alias("constructor")),
          "Hologram.MisuseError",
          'unknown global role :"Elixir.constructor" - defined global roles are: MyApp.Roles.Admin, MyApp.Roles.Support',
        );
      });

      // The role is checked before the user, so a mistyped one fails for every session alike.
      it("raises on a module that is not a global role for an anonymous session", () => {
        assertBoxedError(
          () => hasRole(Type.nil(), Type.alias("MyApp.Roles.Nobody")),
          "Hologram.MisuseError",
          "unknown global role MyApp.Roles.Nobody - defined global roles are: MyApp.Roles.Admin, MyApp.Roles.Support",
        );
      });

      it("raises naming no global role when the build defines none", () => {
        defineModel();

        assertBoxedError(
          () =>
            hasRole(Type.bitstring(ALICE), Type.alias("MyApp.Roles.Nobody")),
          "Hologram.MisuseError",
          "unknown global role MyApp.Roles.Nobody - no module is defined with use Hologram.Role",
        );
      });
    });

    // Mirrors describe "has_role?/3" in test/elixir/hologram/auth_test.exs case for case where the
    // browser can, the refusal sentence string for string, and adds what only this side has: a
    // grant revoked in an action is gone from the answer before anything is sent. Always update
    // both together.
    describe("has_role?/3", () => {
      const hasRole = Elixir_Hologram_Auth["has_role?/3"];

      it("holds a role granted on the row", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
          Type.boolean(true),
        );
      });

      it("holds a role granted on the whole entity type", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: null, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
          Type.boolean(true),
        );
      });

      it("holds the role an extending role reaches", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "owner"}),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
          Type.boolean(true),
        );
      });

      it("does not hold a role that extends the held one", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.atom("owner"), document()),
          Type.boolean(false),
        );
      });

      it("does not hold a role granted on another row", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: FOLDER_ID,
            entity_type: DOCUMENT,
            role: "editor",
          }),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
          Type.boolean(false),
        );
      });

      it("does not hold a role granted to another user", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({
            entity_id: DOC,
            entity_type: DOCUMENT,
            role: "editor",
            user_id: BOB,
          }),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
          Type.boolean(false),
        );
      });

      it("takes the user entity", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(
            Type.struct(USER, [[Type.atom("id"), Type.bitstring(ALICE)]]),
            Type.atom("editor"),
            document(),
          ),
          Type.boolean(true),
        );
      });

      it("answers false for an anonymous session", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(Type.nil(), Type.atom("editor"), document()),
          Type.boolean(false),
        );
      });

      it("answers false for an id the framework never generated", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(Type.bitstring("not-an-id"), Type.atom("editor"), document()),
          Type.boolean(false),
        );
      });

      it("matches the type-wide grant alone on a struct with no id", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(
            Type.bitstring(ALICE),
            Type.atom("editor"),
            document({id: null}),
          ),
          Type.boolean(false),
        );

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: null, entity_type: DOCUMENT, role: "viewer"}),
        );

        assert.deepStrictEqual(
          hasRole(
            Type.bitstring(ALICE),
            Type.atom("viewer"),
            document({id: null}),
          ),
          Type.boolean(true),
        );
      });

      it("asks about the type-wide grant alone when given the entity type", () => {
        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(
            Type.bitstring(ALICE),
            Type.atom("editor"),
            Type.alias(DOCUMENT),
          ),
          Type.boolean(false),
        );

        LocalDatabase.putRow(
          GRANT,
          grantRow({entity_id: null, entity_type: DOCUMENT, role: "editor"}),
        );

        assert.deepStrictEqual(
          hasRole(
            Type.bitstring(ALICE),
            Type.atom("editor"),
            Type.alias(DOCUMENT),
          ),
          Type.boolean(true),
        );
      });

      // Alice leaves: her own row needs no permission to revoke, and the overlay hides it at once.
      it("answers from the overlay, so a revocation an action made counts before it is sent", () => {
        LocalDatabase.putRow(GRANT, {
          $revisions: {},
          entity_id: DOC,
          entity_type: DOCUMENT,
          id: deriveGrantId(ALICE, DOCUMENT, DOC, "editor"),
          role: "editor",
          user_id: ALICE,
        });

        LocalDatabase.actorKey = ALICE;
        LocalDatabase.actorEntityId = ALICE;
        Batches.reset();
        Batches.open("leave");

        try {
          assert.deepStrictEqual(
            hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
            Type.boolean(true),
          );

          Elixir_Hologram_Auth["revoke_role/3"](
            Type.bitstring(ALICE),
            Type.atom("editor"),
            document(),
          );

          assert.deepStrictEqual(
            hasRole(Type.bitstring(ALICE), Type.atom("editor"), document()),
            Type.boolean(false),
          );
        } finally {
          Batches.reset();
          LocalDatabase.actorKey = null;
          LocalDatabase.actorEntityId = null;
        }
      });

      it("raises on a role the entity type does not declare", () => {
        assertBoxedError(
          () =>
            hasRole(Type.bitstring(ALICE), Type.atom("publisher"), document()),
          "Hologram.MisuseError",
          "unknown role :publisher for MyApp.Document - declared roles are: :editor, :owner, :viewer",
        );
      });

      // A type declaring no role ships no entry unless a page reaches it, and the refusal is the
      // server's all the same - the role is checked before anything is read off the struct.
      it("raises on a role for an entity type declaring none", () => {
        assertBoxedError(
          () =>
            hasRole(
              Type.bitstring(ALICE),
              Type.atom("editor"),
              Type.struct("MyApp.Note", [
                [Type.atom("id"), Type.bitstring(DOC)],
              ]),
            ),
          "Hologram.MisuseError",
          "unknown role :editor for MyApp.Note - declared roles are: ",
        );
      });

      // The role is checked before the user, so a mistyped one fails for every session alike.
      it("raises on a role the entity type does not declare for an anonymous session", () => {
        assertBoxedError(
          () => hasRole(Type.nil(), Type.atom("publisher"), document()),
          "Hologram.MisuseError",
          "unknown role :publisher for MyApp.Document - declared roles are: :editor, :owner, :viewer",
        );
      });
    });
  });

  // IMPORTANT!
  // Each test here has a related Elixir test in test/elixir/hologram/auth/role_grant_test.exs
  // (describe "derive_id/4"), and the three pinned vectors are the same strings on both sides.
  // Always update both together.
  describe("deriveGrantId()", () => {
    const USER_ID = "02y1zRviSAYGVwSyzxs4qA";
    const OTHER_USER_ID = "02y1zRviSAYGVwSyzxs4qB";
    const RESOURCE_ID = "02y1zRviSAYGVwSyzxs4q8";
    const RESOURCE_TYPE = "Hologram.Test.Fixtures.Policy.Module2";

    it("answers the same id for the same grant", () => {
      assert.equal(
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
      );
    });

    it("answers a different id for a different role on the same resource", () => {
      assert.notEqual(
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "admin"),
      );
    });

    it("answers a different id for the same role held by a different user", () => {
      assert.notEqual(
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
        deriveGrantId(OTHER_USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
      );
    });

    it("answers a version 5 id under the RFC variant, as an entity id", () => {
      const id = deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member");

      assert.isTrue(Utils.isEntityId(id));

      assert.match(
        Utils.entityIdToUuid(id),
        /^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
      );
    });

    it("derives a type-wide grant, which names no entity id", () => {
      assert.notEqual(
        deriveGrantId(USER_ID, RESOURCE_TYPE, null, "member"),
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
      );
    });

    // The vectors the server pins, from the same inputs. The third carries a role name outside
    // ASCII: the name is hashed as UTF-8, and a twin reading UTF-16 code units would pass the first
    // two and diverge on this one.
    it("answers the vectors the server twin is held to", () => {
      assert.equal(
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "member"),
        "1Lf1ua2cLkzFFU7EXpk9WA",
      );

      assert.equal(
        deriveGrantId(
          USER_ID,
          null,
          null,
          "Hologram.Test.Fixtures.Role.Module1",
        ),
        "7Kk20ttSQPWqmKPr4oRnay",
      );

      assert.equal(
        deriveGrantId(USER_ID, RESOURCE_TYPE, RESOURCE_ID, "café"),
        "41DGUEuAJu7pquECzp0tqS",
      );
    });
  });

  // The pair every grant the browser writes goes through: what the row is, and what it is called.
  // Both are taken over the grant the deriveGrantId() vectors above pin, so the id asserted here is
  // the one the server derives for the same four parts.
  describe("a grant written into a batch", () => {
    let originalSync;

    // The type is spelled as the vectors above spell it: a grant row names its scope by the entity
    // type's own name, so the pinned id derives from the same four parts the server hashes.
    const ENTITY_TYPE = "Hologram.Test.Fixtures.Policy.Module2";
    const GRANT_ID = "1Lf1ua2cLkzFFU7EXpk9WA";
    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;

    const ACTOR_ID = "02y1zRviSAYGVwSyzxs4q9";
    const RESOURCE_ID = "02y1zRviSAYGVwSyzxs4q8";
    const USER_ID = "02y1zRviSAYGVwSyzxs4qA";

    let timers;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;

      globalThis.Hologram.sync = {
        model: {
          [ENTITY_TYPE]: {
            attributes: {id: "id"},
            policy: {},
            relationships: {},
            roles: ["member"],
            serverOnly: [],
          },
        },
      };

      Model.reset();
      Clock.reset();
      timers = sinon.useFakeTimers(NOW_MS);
    });

    afterEach(() => {
      timers.restore();

      globalThis.Hologram.sync = originalSync;
    });

    describe("grantEntry()", () => {
      // The granter and the holder are apart here on purpose: a grant is written for somebody as
      // often as for oneself, and only one of the two is part of the id.
      it("builds the create the grant store's row is written as", () => {
        assert.deepStrictEqual(
          grantEntry(USER_ID, ENTITY_TYPE, RESOURCE_ID, "member", ACTOR_ID),
          {
            entity_id: GRANT_ID,
            entity_type: "Hologram.Auth.RoleGrant",
            new_data: {
              granted_by_id: ACTOR_ID,
              entity_id: RESOURCE_ID,
              entity_type: ENTITY_TYPE,
              role: "member",
              user_id: USER_ID,
            },
            op: "create",
            stamp: STAMP,
          },
        );
      });
    });

    describe("grantId()", () => {
      it("names the row from the type's own name", () => {
        assert.equal(
          grantId(USER_ID, ENTITY_TYPE, RESOURCE_ID, "member"),
          GRANT_ID,
        );
      });
    });
  });

  // IMPORTANT!
  // Each test here mirrors a message test in test/elixir/hologram/auth_test.exs (the grant_role/3
  // and revoke_role/3 describes) string for string, with the fixtures' names swapped for this
  // file's model. Always update both together. What the browser cannot mirror is the "extends"
  // sentence - the model entry carries role names and not their chains - which is why no test here
  // holds a role that extends another.
  // Shared by the describes below: a model with one resource type declaring three roles, its gate
  // rules given per test, and the grant store.
  const GATED_DOCUMENT = "MyApp.Document";
  const GATED_GRANT = "Hologram.Auth.RoleGrant";
  const GATED_ALICE = "02wSyz8E9khZO7aC2RayBN";
  const GATED_BOB = "02wSyz8E9khZO7aC2RayBO";
  const GATED_DOC = "02wSyz8E9khZO7aC2RayEj";

  const gateRule = (to) => ({predicates: [], to: to, via: null});

  const gatedGrantRow = (overrides) => ({
    id: `grant-${Object.values(overrides).join("-")}`,
    entity_id: null,
    entity_type: null,
    role: "viewer",
    user_id: GATED_ALICE,
    ...overrides,
  });

  const defineGates = (policy) => {
    globalThis.Hologram.sync = {
      model: {
        [GATED_DOCUMENT]: {
          attributes: {id: "id"},
          policy: policy,
          relationships: {},
          roles: ["editor", "owner", "viewer"],
          serverOnly: [],
        },
        [GATED_GRANT]: {
          attributes: {
            id: "id",
            entity_id: "id",
            entity_type: "enum",
            role: "enum",
          },
          policy: {},
          relationships: {},
          roles: [],
          serverOnly: [],
        },
      },
    };

    Model.reset();
  };

  describe("unqualifiedRoleMessage()", () => {
    let originalSync;

    const DOCUMENT = GATED_DOCUMENT;
    const GRANT = GATED_GRANT;
    const ALICE = GATED_ALICE;
    const DOC = GATED_DOC;
    const rule = gateRule;
    const grantRow = gatedGrantRow;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;

      defineGates({});
      LocalDatabase.reset();
    });

    afterEach(() => {
      globalThis.Hologram.sync = originalSync;
    });

    it("names the resource when the acting user holds no role there", () => {
      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "editor", "grant_role"),
        `the acting user holds no role on MyApp.Document "${DOC}" that may grant :editor`,
      );
    });

    it("names what the held role may grant instead", () => {
      defineGates({"grant_role:viewer": [rule([["own", ["editor"]]])]});

      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
      );

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "owner", "grant_role"),
        `the acting user holds :editor on MyApp.Document "${DOC}", ` +
          "which may grant :viewer but not :owner. " +
          "Declare `allow {:grant_role, :owner}, to: :editor` on MyApp.Document if that is intended.",
      );
    });

    it("says the held role may grant no role there", () => {
      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "viewer"}),
      );

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "editor", "grant_role"),
        `the acting user holds :viewer on MyApp.Document "${DOC}", ` +
          "which may grant no role there, :editor included. " +
          "Declare `allow {:grant_role, :editor}, to: :viewer` on MyApp.Document if that is intended.",
      );
    });

    it("joins several held roles and lists them in the declaration", () => {
      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "viewer"}),
      );
      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
      );

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "owner", "grant_role"),
        `the acting user holds :editor and :viewer on MyApp.Document "${DOC}", ` +
          "which may grant no role there, :owner included. " +
          "Declare `allow {:grant_role, :owner}, to: [:editor, :viewer]` on MyApp.Document if that is intended.",
      );
    });

    // The server sorts the names by their characters, so a digit comes before an underscore - an
    // order a locale-aware comparison doesn't keep.
    it("lists held roles in the order the server lists them", () => {
      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor_a"}),
      );
      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor2"}),
      );

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "owner", "grant_role"),
        `the acting user holds :editor2 and :editor_a on MyApp.Document "${DOC}", ` +
          "which may grant no role there, :owner included. " +
          "Declare `allow {:grant_role, :owner}, to: [:editor2, :editor_a]` on MyApp.Document if that is intended.",
      );
    });

    it("counts a type-wide grant and a global role, modules after own names", () => {
      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: null, entity_type: DOCUMENT, role: "editor"}),
      );
      LocalDatabase.putRow(GRANT, grantRow({role: "MyApp.Roles.Admin"}));

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "owner", "grant_role"),
        `the acting user holds :editor and MyApp.Roles.Admin on MyApp.Document "${DOC}", ` +
          "which may grant no role there, :owner included. " +
          "Declare `allow {:grant_role, :owner}, to: [:editor, MyApp.Roles.Admin]` on MyApp.Document if that is intended.",
      );
    });

    it("leaves out a role held on another resource", () => {
      LocalDatabase.putRow(
        GRANT,
        grantRow({
          entity_id: "02wSyz8E9khZO7aC2RayEk",
          entity_type: DOCUMENT,
          role: "editor",
        }),
      );

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "editor", "grant_role"),
        `the acting user holds no role on MyApp.Document "${DOC}" that may grant :editor`,
      );
    });

    it("speaks of revoking for the revoke gate", () => {
      defineGates({"revoke_role:viewer": [rule([["own", ["editor"]]])]});

      LocalDatabase.putRow(
        GRANT,
        grantRow({entity_id: DOC, entity_type: DOCUMENT, role: "editor"}),
      );

      assert.equal(
        unqualifiedRoleMessage(DOCUMENT, DOC, ALICE, "owner", "revoke_role"),
        `the acting user holds :editor on MyApp.Document "${DOC}", ` +
          "which may revoke :viewer but not :owner. " +
          "Declare `allow {:revoke_role, :owner}, to: :editor` on MyApp.Document if that is intended.",
      );
    });
  });

  describe("loggedInWriteMessage()", () => {
    it("spells the verb into the sentence", () => {
      assert.equal(
        loggedInWriteMessage("granted"),
        "a role is granted only by a logged-in user - nobody is logged in",
      );
    });
  });

  describe("trustedWriteMessage()", () => {
    it("spells the scope and the verb into the sentence", () => {
      assert.equal(
        trustedWriteMessage("type-wide", "revoked"),
        "type-wide roles are revoked only by server code claiming trust: true or running outside a session",
      );
    });
  });

  // IMPORTANT!
  // Mirrors test/elixir/hologram/auth_test.exs (describe "grant_role/3") where the browser can -
  // the argument refusals and the gate are the same sentences - and adds what only this side has:
  // the row in the batch, its visibility before anything is sent, and the action it must run in.
  // Always update both together.
  describe("grant_role/3", () => {
    let originalSync;

    const grant = Elixir_Hologram_Auth["grant_role/3"];
    const can = Elixir_Hologram_Auth["can?/3"];

    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;

    const document = () =>
      Type.struct(GATED_DOCUMENT, [
        [Type.atom("id"), Type.bitstring(GATED_DOC)],
      ]);

    let timers;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;

      defineGates({"grant_role:viewer": [gateRule([["own", ["editor"]]])]});
      Batches.reset();
      Clock.reset();
      LocalDatabase.reset();
      LocalDatabase.actorKey = GATED_ALICE;
      LocalDatabase.actorEntityId = GATED_ALICE;
      LocalDatabase.putRow(
        GATED_GRANT,
        gatedGrantRow({
          entity_id: GATED_DOC,
          entity_type: GATED_DOCUMENT,
          role: "editor",
        }),
      );
      timers = sinon.useFakeTimers(NOW_MS);
      Batches.open("grants");
    });

    afterEach(() => {
      timers.restore();
      Batches.reset();
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      globalThis.Hologram.sync = originalSync;
    });

    it("appends a create of the grant row with the acting user as its granter", () => {
      const result = grant(
        Type.bitstring(GATED_BOB),
        Type.atom("viewer"),
        document(),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          entity_id: deriveGrantId(
            GATED_BOB,
            GATED_DOCUMENT,
            GATED_DOC,
            "viewer",
          ),
          entity_type: GATED_GRANT,
          new_data: {
            granted_by_id: GATED_ALICE,
            entity_id: GATED_DOC,
            entity_type: GATED_DOCUMENT,
            role: "viewer",
            user_id: GATED_BOB,
          },
          op: "create",
          stamp: STAMP,
        },
      ]);
    });

    it("appends the same create through grant_role/4 with no options", () => {
      const result = Elixir_Hologram_Auth["grant_role/4"](
        Type.bitstring(GATED_BOB),
        Type.atom("viewer"),
        document(),
        Type.list(),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));

      const writes = Batches.current().writes;

      assert.equal(writes.length, 1);
      assert.equal(writes[0].op, "create");
      assert.equal(
        writes[0].entity_id,
        deriveGrantId(GATED_BOB, GATED_DOCUMENT, GATED_DOC, "viewer"),
      );
    });

    it("takes the user as a struct as well as a bare id", () => {
      const user = Type.struct("MyApp.User", [
        [Type.atom("id"), Type.bitstring(GATED_BOB)],
      ]);

      grant(user, Type.atom("viewer"), document());

      assert.equal(Batches.current().writes[0].new_data.user_id, GATED_BOB);
    });

    // The pending row is readable through the overlay, so a check that reads grants sees it the
    // moment the verb returns - before anything is sent.
    it("makes the grant visible to can?/3 before anything is sent", () => {
      defineGates({
        "grant_role:viewer": [gateRule([["own", ["editor"]]])],
        read: [gateRule([["own", ["viewer"]]])],
      });

      assert.deepStrictEqual(
        can(Type.bitstring(GATED_BOB), Type.atom("read"), document()),
        Type.boolean(false),
      );

      grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document());

      assert.deepStrictEqual(
        can(Type.bitstring(GATED_BOB), Type.atom("read"), document()),
        Type.boolean(true),
      );
    });

    it("answers :ok and appends nothing for a grant the client already holds", () => {
      LocalDatabase.putRow(GATED_GRANT, {
        id: deriveGrantId(GATED_BOB, GATED_DOCUMENT, GATED_DOC, "viewer"),
        entity_id: GATED_DOC,
        entity_type: GATED_DOCUMENT,
        role: "viewer",
        user_id: GATED_BOB,
      });

      const result = grant(
        Type.bitstring(GATED_BOB),
        Type.atom("viewer"),
        document(),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("raises on a role the resource type does not declare", () => {
      assertBoxedError(
        () =>
          grant(Type.bitstring(GATED_BOB), Type.atom("publisher"), document()),
        "Hologram.MisuseError",
        "unknown role :publisher for MyApp.Document - declared roles are: :editor, :owner, :viewer",
      );
    });

    it("raises the teaching message for a role the acting user may not grant", () => {
      assertBoxedError(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("owner"), document()),
        "Hologram.AccessDeniedError",
        `the acting user holds :editor on MyApp.Document "${GATED_DOC}", ` +
          "which may grant :viewer but not :owner. " +
          "Declare `allow {:grant_role, :owner}, to: :editor` on MyApp.Document if that is intended.",
      );
    });

    // The server asks the gate before it writes, and answers a held grant with :ok only after the
    // gate passed - so a browser holding the row still refuses an actor who may not grant it.
    it("asks the gate before it looks for a grant already held", () => {
      LocalDatabase.putRow(GATED_GRANT, {
        id: deriveGrantId(GATED_BOB, GATED_DOCUMENT, GATED_DOC, "owner"),
        entity_id: GATED_DOC,
        entity_type: GATED_DOCUMENT,
        role: "owner",
        user_id: GATED_BOB,
      });

      assertBoxedError(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("owner"), document()),
        "Hologram.AccessDeniedError",
        `the acting user holds :editor on MyApp.Document "${GATED_DOC}", ` +
          "which may grant :viewer but not :owner. " +
          "Declare `allow {:grant_role, :owner}, to: :editor` on MyApp.Document if that is intended.",
      );
    });

    it("raises on a type-wide grant", () => {
      assertBoxedError(
        () =>
          grant(
            Type.bitstring(GATED_BOB),
            Type.atom("viewer"),
            Type.alias(GATED_DOCUMENT),
          ),
        "Hologram.AccessDeniedError",
        "type-wide roles are granted only by server code claiming trust: true or running outside a session",
      );
    });

    it("raises when nobody is logged in", () => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      assertBoxedError(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.AccessDeniedError",
        "a role is granted only by a logged-in user - nobody is logged in",
      );
    });

    // The server's batch answers a user id no user entity can have as nobody, so this does too.
    it("raises for a user id no user entity can have, as for nobody", () => {
      LocalDatabase.actorKey = 7;
      LocalDatabase.actorEntityId = null;

      assertBoxedError(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.AccessDeniedError",
        "a role is granted only by a logged-in user - nobody is logged in",
      );

      assert.deepStrictEqual(Batches.current().writes, []);
    });

    it("raises on a user id that is not an entity id", () => {
      assertBoxedError(
        () => grant(Type.bitstring("nope"), Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        'invalid user id "nope" - entity ids are strings of 22 base62 characters',
      );
    });

    // The validator's pattern takes the newline the uuid encoder refuses, and the server refuses it
    // with the same sentence.
    it("raises on a user id followed by a newline", () => {
      const userId = Type.bitstring(`${GATED_BOB}\n`);

      assertBoxedError(
        () => grant(userId, Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        `invalid user id ${Interpreter.inspect(userId)} - entity ids are strings of 22 base62 characters`,
      );
    });

    // The server refuses the same map with the same sentence, in describe "grant_role/2" of
    // test/elixir/hologram/auth_test.exs.
    it("raises on a map with no id as the user it is", () => {
      assertBoxedError(
        () => grant(Type.map([]), Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        "invalid user id %{} - entity ids are strings of 22 base62 characters",
      );
    });

    it("raises outside an action", () => {
      Batches.reset();

      assertBoxedError(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        "grant_role was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
      );
    });

    it("raises when the user changed while the action was suspended", () => {
      LocalDatabase.actorKey = "someone-else";

      assertBoxedError(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        "grant_role was called after the logged-in user changed while this action was suspended - writes made for the new user belong in a new action",
      );
    });

    it("raises when the write takes the batch over its size limit", () => {
      assertBatchLimit(() =>
        grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
      );
    });

    it("raises in a spawned process", () => {
      assertWriteRefusedInProcess(
        () => grant(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "grant_role",
      );
    });
  });

  describe("the trust claim on the grant verbs", () => {
    const trustOpts = () =>
      Type.keywordList([[Type.atom("trust"), Type.boolean(true)]]);

    const otherOpts = () =>
      Type.keywordList([[Type.atom("nope"), Type.boolean(true)]]);

    const user = () => Type.bitstring(GATED_BOB);
    const admin = () => Type.alias("MyApp.Roles.Admin");

    const document = () =>
      Type.struct(GATED_DOCUMENT, [
        [Type.atom("id"), Type.bitstring(GATED_DOC)],
      ]);

    const trustMessage =
      "trust is the server's authority - a client cannot claim it";

    it("grant_role/3 refuses :global", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["grant_role/3"](
            user(),
            admin(),
            Type.atom("global"),
          ),
        "Hologram.AccessDeniedError",
        "global roles are granted only by server code claiming trust: true or running outside a session",
      );
    });

    it("grant_role/3 refuses options in the entity's place", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["grant_role/3"](user(), admin(), trustOpts()),
        "Hologram.MisuseError",
        "grant_role takes an entity, an entity type or :global as its third argument, got: [trust: true] - options go fourth",
      );
    });

    it("grant_role/4 refuses it for a global role", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["grant_role/4"](
            user(),
            admin(),
            Type.atom("global"),
            trustOpts(),
          ),
        "Hologram.MisuseError",
        trustMessage,
      );
    });

    it("grant_role/4 refuses options that are not a list", () => {
      for (const opts of [Type.atom("nope"), Type.integer(1), Type.tuple()]) {
        assertBoxedError(
          () =>
            Elixir_Hologram_Auth["grant_role/4"](
              user(),
              Type.atom("viewer"),
              document(),
              opts,
            ),
          "Hologram.MisuseError",
          `grant_role takes trust: true as its only option, got: ${Interpreter.inspect(opts)}`,
        );
      }
    });

    it("grant_role/4 refuses it", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["grant_role/4"](
            user(),
            Type.atom("viewer"),
            document(),
            trustOpts(),
          ),
        "Hologram.MisuseError",
        trustMessage,
      );
    });

    it("grant_role/4 refuses any other option", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["grant_role/4"](
            user(),
            Type.atom("viewer"),
            document(),
            otherOpts(),
          ),
        "Hologram.MisuseError",
        "grant_role takes trust: true as its only option, got: [nope: true]",
      );
    });

    it("revoke_role/3 refuses :global", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["revoke_role/3"](
            user(),
            admin(),
            Type.atom("global"),
          ),
        "Hologram.AccessDeniedError",
        "global roles are revoked only by server code claiming trust: true or running outside a session",
      );
    });

    it("revoke_role/3 refuses options in the entity's place", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["revoke_role/3"](user(), admin(), trustOpts()),
        "Hologram.MisuseError",
        "revoke_role takes an entity, an entity type or :global as its third argument, got: [trust: true] - options go fourth",
      );
    });

    it("revoke_role/4 refuses it for a global role", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["revoke_role/4"](
            user(),
            admin(),
            Type.atom("global"),
            trustOpts(),
          ),
        "Hologram.MisuseError",
        trustMessage,
      );
    });

    it("revoke_role/4 refuses options that are not a list", () => {
      for (const opts of [Type.atom("nope"), Type.integer(1), Type.tuple()]) {
        assertBoxedError(
          () =>
            Elixir_Hologram_Auth["revoke_role/4"](
              user(),
              Type.atom("viewer"),
              document(),
              opts,
            ),
          "Hologram.MisuseError",
          `revoke_role takes trust: true as its only option, got: ${Interpreter.inspect(opts)}`,
        );
      }
    });

    it("revoke_role/4 refuses it", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["revoke_role/4"](
            user(),
            Type.atom("viewer"),
            document(),
            trustOpts(),
          ),
        "Hologram.MisuseError",
        trustMessage,
      );
    });

    it("revoke_role/4 refuses any other option", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["revoke_role/4"](
            user(),
            Type.atom("viewer"),
            document(),
            otherOpts(),
          ),
        "Hologram.MisuseError",
        "revoke_role takes trust: true as its only option, got: [nope: true]",
      );
    });
  });

  describe("grant_role/2", () => {
    it("raises - a global grant is trusted-only", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["grant_role/2"](
            Type.bitstring(GATED_BOB),
            Type.alias("MyApp.Roles.Admin"),
          ),
        "Hologram.AccessDeniedError",
        "global roles are granted only by server code claiming trust: true or running outside a session",
      );
    });
  });

  // IMPORTANT!
  // Mirrors test/elixir/hologram/auth_test.exs (describe "revoke_role/3") where the browser can -
  // the argument refusals and the gate are the same sentences - and adds what only this side has:
  // the delete in the batch carrying the row's revisions, the row gone from can?/3's view before
  // anything is sent, and a row the client does not hold. Always update both together.
  describe("revoke_role/3", () => {
    let originalSync;

    const revoke = Elixir_Hologram_Auth["revoke_role/3"];
    const can = Elixir_Hologram_Auth["can?/3"];

    const NOW_MS = 1_756_100_000_123;
    const STAMP = NOW_MS * 1000;
    const REVISIONS = {entity_id: 7, entity_type: 7, role: 7, user_id: 7};

    const document = () =>
      Type.struct(GATED_DOCUMENT, [
        [Type.atom("id"), Type.bitstring(GATED_DOC)],
      ]);

    const heldRow = (userId, role) => ({
      $revisions: REVISIONS,
      id: deriveGrantId(userId, GATED_DOCUMENT, GATED_DOC, role),
      entity_id: GATED_DOC,
      entity_type: GATED_DOCUMENT,
      role: role,
      user_id: userId,
    });

    let timers;

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;

      defineGates({
        read: [gateRule([["own", ["viewer"]]])],
        "revoke_role:viewer": [gateRule([["own", ["editor"]]])],
      });
      Batches.reset();
      Clock.reset();
      LocalDatabase.reset();
      LocalDatabase.actorKey = GATED_ALICE;
      LocalDatabase.actorEntityId = GATED_ALICE;
      LocalDatabase.putRow(GATED_GRANT, heldRow(GATED_ALICE, "editor"));
      LocalDatabase.putRow(GATED_GRANT, heldRow(GATED_BOB, "viewer"));
      timers = sinon.useFakeTimers(NOW_MS);
      Batches.open("grants");
    });

    afterEach(() => {
      timers.restore();
      Batches.reset();
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      globalThis.Hologram.sync = originalSync;
    });

    it("appends the same delete through revoke_role/4 with no options", () => {
      const result = Elixir_Hologram_Auth["revoke_role/4"](
        Type.bitstring(GATED_BOB),
        Type.atom("viewer"),
        document(),
        Type.list(),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));

      const writes = Batches.current().writes;

      assert.equal(writes.length, 1);
      assert.equal(writes[0].op, "delete");
      assert.equal(
        writes[0].entity_id,
        deriveGrantId(GATED_BOB, GATED_DOCUMENT, GATED_DOC, "viewer"),
      );
    });

    it("appends a delete of the held row carrying its revisions and its grant", () => {
      const result = revoke(
        Type.bitstring(GATED_BOB),
        Type.atom("viewer"),
        document(),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));

      assert.deepStrictEqual(Batches.current().writes, [
        {
          base_revisions: REVISIONS,
          entity_id: deriveGrantId(
            GATED_BOB,
            GATED_DOCUMENT,
            GATED_DOC,
            "viewer",
          ),
          entity_type: GATED_GRANT,
          old_data: {
            entity_id: GATED_DOC,
            entity_type: GATED_DOCUMENT,
            role: "viewer",
            user_id: GATED_BOB,
          },
          op: "delete",
          stamp: STAMP,
        },
      ]);
    });

    it("hides the grant from can?/3 before anything is sent", () => {
      assert.deepStrictEqual(
        can(Type.bitstring(GATED_BOB), Type.atom("read"), document()),
        Type.boolean(true),
      );

      revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document());

      assert.deepStrictEqual(
        can(Type.bitstring(GATED_BOB), Type.atom("read"), document()),
        Type.boolean(false),
      );
    });

    // Carol holds nothing. The gate passes (the actor may revoke viewer), and then there is no row.
    it("answers :ok and appends nothing for a role the user does not hold", () => {
      const CAROL = "02wSyz8E9khZO7aC2RayBP";

      const result = revoke(
        Type.bitstring(CAROL),
        Type.atom("viewer"),
        document(),
      );

      assert.deepStrictEqual(result, Type.atom("ok"));
      assert.deepStrictEqual(Batches.current().writes, []);
    });

    // No rule lets an editor revoke editor - the row is the acting user's own, which is how a
    // member leaves.
    it("revokes the acting user's own row without asking the gate", () => {
      revoke(Type.bitstring(GATED_ALICE), Type.atom("editor"), document());

      assert.equal(Batches.current().writes.length, 1);
      assert.equal(
        Batches.current().writes[0].entity_id,
        deriveGrantId(GATED_ALICE, GATED_DOCUMENT, GATED_DOC, "editor"),
      );
    });

    it("raises the teaching message for another user's row the acting user may not revoke", () => {
      LocalDatabase.putRow(GATED_GRANT, heldRow(GATED_BOB, "owner"));

      assertBoxedError(
        () => revoke(Type.bitstring(GATED_BOB), Type.atom("owner"), document()),
        "Hologram.AccessDeniedError",
        `the acting user holds :editor on MyApp.Document "${GATED_DOC}", ` +
          "which may revoke :viewer but not :owner. " +
          "Declare `allow {:revoke_role, :owner}, to: :editor` on MyApp.Document if that is intended.",
      );
    });

    // The server authorizes before it looks for the row, so a row the client does not hold is still
    // refused to an actor who may not revoke it - never a silent :ok.
    it("asks the gate before it looks for the row", () => {
      assertBoxedError(
        () => revoke(Type.bitstring(GATED_BOB), Type.atom("owner"), document()),
        "Hologram.AccessDeniedError",
        `the acting user holds :editor on MyApp.Document "${GATED_DOC}", ` +
          "which may revoke :viewer but not :owner. " +
          "Declare `allow {:revoke_role, :owner}, to: :editor` on MyApp.Document if that is intended.",
      );
    });

    it("raises on a type-wide revocation", () => {
      assertBoxedError(
        () =>
          revoke(
            Type.bitstring(GATED_BOB),
            Type.atom("viewer"),
            Type.alias(GATED_DOCUMENT),
          ),
        "Hologram.AccessDeniedError",
        "type-wide roles are revoked only by server code claiming trust: true or running outside a session",
      );
    });

    it("raises when nobody is logged in", () => {
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      assertBoxedError(
        () =>
          revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.AccessDeniedError",
        "a role is revoked only by a logged-in user - nobody is logged in",
      );
    });

    it("raises for a user id no user entity can have, as for nobody", () => {
      LocalDatabase.actorKey = "abc";
      LocalDatabase.actorEntityId = null;

      assertBoxedError(
        () =>
          revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.AccessDeniedError",
        "a role is revoked only by a logged-in user - nobody is logged in",
      );
    });

    it("raises outside an action", () => {
      Batches.reset();

      assertBoxedError(
        () =>
          revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        "revoke_role was called outside an action - a client write happens inside an action, whose writes ship together when it returns",
      );
    });

    it("raises when the user changed while the action was suspended", () => {
      LocalDatabase.actorKey = "someone-else";

      assertBoxedError(
        () =>
          revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "Hologram.MisuseError",
        "revoke_role was called after the logged-in user changed while this action was suspended - writes made for the new user belong in a new action",
      );
    });

    it("raises when the write takes the batch over its size limit", () => {
      assertBatchLimit(() =>
        revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
      );
    });

    it("raises in a spawned process", () => {
      assertWriteRefusedInProcess(
        () =>
          revoke(Type.bitstring(GATED_BOB), Type.atom("viewer"), document()),
        "revoke_role",
      );
    });
  });

  describe("revoke_role/2", () => {
    it("raises - a global revocation is trusted-only", () => {
      assertBoxedError(
        () =>
          Elixir_Hologram_Auth["revoke_role/2"](
            Type.bitstring(GATED_BOB),
            Type.alias("MyApp.Roles.Admin"),
          ),
        "Hologram.AccessDeniedError",
        "global roles are revoked only by server code claiming trust: true or running outside a session",
      );
    });
  });

  // What db_test.mjs's batch entries only imply, asserted as the answer a page would get: a row the
  // browser has just made carries its creator's roles, so a check gated on one passes from the local
  // database alone, before anything is sent. The unit twin of the feature that grants on a row the
  // same action created.
  describe("a creator's own grant", () => {
    let originalSync;

    const NOTE = "MyApp.Note";

    const NOTE_ID = "02wSyz8E9khZO7aC2RayET";
    const OWNER = "02wSyz8E9khZO7aC2RayEU";

    const can = Elixir_Hologram_Auth["can?/3"];
    const create = Elixir_Hologram_DB["create/1"];

    const mayGrantMember = (entity) =>
      can(
        Type.bitstring(OWNER),
        Type.tuple([Type.atom("grant_role"), Type.atom("member")]),
        entity,
      );

    const note = () => Model.box(NOTE, {id: NOTE_ID, title: "alpha"});

    beforeEach(() => {
      originalSync = globalThis.Hologram.sync;

      globalThis.Hologram.sync = {
        model: {
          [NOTE]: {
            attributes: {id: "id", title: "string"},
            constraints: {},
            creatorRoles: ["owner"],
            defaults: {},
            enumValues: {},
            frameworkFields: [],
            policy: {"grant_role:member": [gateRule([["own", ["owner"]]])]},
            relationships: {},
            roles: ["member", "owner"],
            serverOnly: [],
          },
          [GATED_GRANT]: {
            attributes: {
              id: "id",
              entity_id: "id",
              entity_type: "enum",
              role: "enum",
            },
            policy: {},
            relationships: {},
            roles: [],
            serverOnly: [],
          },
        },
      };

      Model.reset();
      Batches.reset();
      Clock.reset();
      LocalDatabase.reset();
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;
      Batches.open("notes");
    });

    afterEach(() => {
      Batches.reset();
      LocalDatabase.actorKey = null;
      LocalDatabase.actorEntityId = null;

      globalThis.Hologram.sync = originalSync;
    });

    it("lets the creator do what the role it takes gates", () => {
      Batches.discard();
      LocalDatabase.actorKey = OWNER;
      LocalDatabase.actorEntityId = OWNER;
      Batches.open("notes");

      const created = Type.tupleGet(create(note()), 1);

      assert.deepStrictEqual(mayGrantMember(created), Type.boolean(true));
    });

    // No acting user, no grants - so the same row made by nobody gates the same check shut.
    it("leaves a row made with nobody signed in ungated", () => {
      const created = Type.tupleGet(create(note()), 1);

      assert.deepStrictEqual(mayGrantMember(created), Type.boolean(false));
    });
  });
});
