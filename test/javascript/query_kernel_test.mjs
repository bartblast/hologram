"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import QueryKernel from "../../assets/js/query_kernel.mjs";
import SyncStream from "../../assets/js/sync_stream.mjs";

import derivedModel from "./support/fixtures/derived_model.mjs";

defineRuntimeGlobals();

// Mirrors the predicate cases of test/elixir/hologram/query/interpreter_test.exs, case for case
// and in the same order, but for its refusal of a term holding a placeholder, which no term in the
// browser holds. That suite proves the reference answers what the database answers, and this one
// proves the client answers what the reference does. The rows here hold what the wire spells
// rather than what Postgres returns: dates and datetimes as canonical strings.
describe("QueryKernel", () => {
  let originalSync;

  beforeEach(() => {
    originalSync = globalThis.Hologram.sync;
  });

  afterEach(() => {
    globalThis.Hologram.sync = originalSync;
  });

  const matches = QueryKernel.matches;

  const rows = {
    ada: {count: 1, id: "r1", priority: 1, username: "ada"},
    bob: {count: 2, id: "r2", priority: 3, username: "bob"},
    cleo: {count: 3, id: "r3", priority: null, username: "cleo"},
  };

  const matching = (filter) =>
    Object.values(rows)
      .filter((row) => matches(row, filter))
      .map((row) => row.username);

  describe("chainRows()", () => {
    const LABEL = "MyApp.Label";
    const NOTE = "MyApp.Note";
    const TASK = "MyApp.Task";

    const inverse = (type, forward, reference = false) => ({
      forward,
      reference,
      sort: [],
      toMany: true,
      type,
    });

    // The tab's own `tasks` reverses `labels`. The rules in force read the given one.
    const define = (redefined) => {
      globalThis.Hologram.sync = {
        model: {
          [LABEL]: {
            attributes: {id: "id"},
            inverses: {tasks: inverse(TASK, "labels")},
            redefinedInverses: redefined
              ? {tasks: {...redefined, isRedefined: true}}
              : {},
            relationships: {},
          },
          [NOTE]: {
            attributes: {id: "id"},
            relationships: {
              label: {toMany: false, type: LABEL},
              labels: {toMany: true, type: LABEL},
              tasks: {toMany: true, type: TASK},
            },
          },
          [TASK]: {
            attributes: {id: "id"},
            relationships: {
              labels: {toMany: true, type: LABEL},
              old_labels: {toMany: true, type: LABEL},
            },
          },
        },
      };

      Model.reset();
    };

    const ids = (chain) =>
      QueryKernel.chainRows({id: "l1"}, LABEL, chain).map(({id}) => id);

    beforeEach(() => {
      LocalDatabase.reset();
      define(null);

      LocalDatabase.putRow(LABEL, {id: "l1"});
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.putRow(TASK, {id: "t2"});
      LocalDatabase.replaceFacts(TASK, "labels", "t1", ["l1"]);
      LocalDatabase.replaceFacts(TASK, "old_labels", "t2", ["l1"]);
      LocalDatabase.replaceFacts(LABEL, "tasks", "l1", ["t1"]);
    });

    it("reads the ids filed for an inverse no rules redefined", () => {
      assert.deepStrictEqual(ids(["tasks"]), ["t1"]);
    });

    it("reads a redefined inverse of a to-many off the rows whose relationship names the row", () => {
      define(inverse(TASK, "old_labels"));

      assert.deepStrictEqual(ids(["tasks"]), ["t2"]);
    });

    it("folds a pending edge into a redefined inverse", () => {
      define(inverse(TASK, "old_labels"));

      const batch = new Batch("tasks");

      batch.append({
        entity_id: "t1",
        entity_type: TASK,
        op: "add_relationship",
        relationship: "old_labels",
        target_id: "l1",
      });

      Overlay.push(batch);

      try {
        assert.deepStrictEqual(ids(["tasks"]), ["t1", "t2"]);
      } finally {
        Overlay.reset();
      }
    });

    it("reads a redefined inverse of a to-one by the reference field", () => {
      define(inverse(NOTE, "label", true));
      LocalDatabase.putRow(NOTE, {id: "n1", label_id: "l1"});
      LocalDatabase.putRow(NOTE, {id: "n2", label_id: null});

      assert.deepStrictEqual(ids(["tasks"]), ["n1"]);
    });

    it("follows a link after a redefined inverse from the type it leads to", () => {
      define(inverse(NOTE, "labels"));
      LocalDatabase.putRow(NOTE, {id: "n1"});
      LocalDatabase.replaceFacts(NOTE, "labels", "n1", ["l1"]);
      LocalDatabase.replaceFacts(NOTE, "tasks", "n1", ["t2"]);

      assert.deepStrictEqual(ids(["tasks", "tasks"]), ["t2"]);
    });

    it("reads an inverse the tab holds a derived field in place of", () => {
      const model = globalThis.Hologram.sync.model;

      model[LABEL].inverses = {};

      model[LABEL].derived = {
        tasks: {
          definition: {
            query: {
              cardinality: "set",
              entity: NOTE,
              filter: [],
              include: {},
              skip: null,
              sort: [["id", "asc"]],
              source: {chain: ["notes"], owner: LABEL},
              take: null,
            },
          },
          entity: NOTE,
          kind: "set",
        },
      };

      model[LABEL].redefinedInverses = {
        tasks: {...inverse(TASK, "old_labels"), isRedefined: true},
      };

      Model.reset();

      assert.deepStrictEqual(ids(["tasks"]), ["t2"]);
      assert.deepStrictEqual(ids(["tasks", "old_labels"]), ["l1"]);
    });

    it("leaves the tab's own inverse to the queries of a page", () => {
      define(inverse(TASK, "old_labels"));

      const filter = [
        {
          filter: [["id", "==", "t1"]],
          quantifier: "any",
          source: ["tasks"],
        },
      ];

      assert.isTrue(QueryKernel.matches({id: "l1"}, filter, LABEL));
    });
  });

  describe("matches() - equality and membership", () => {
    it("matches a value", () => {
      assert.deepEqual(matching([["priority", "==", 3]]), ["bob"]);
    });

    // Null is a value like any other here: an unset attribute is unequal to a set one, so a
    // negated equality names the rows that never had it either.
    it("matches what is unequal, missing values included", () => {
      assert.deepEqual(matching([["priority", "!=", 3]]), ["ada", "cleo"]);
    });

    it("matches an unset attribute", () => {
      assert.deepEqual(matching([["priority", "==", null]]), ["cleo"]);
    });

    it("matches what is set", () => {
      assert.deepEqual(matching([["priority", "!=", null]]), ["ada", "bob"]);
    });

    it("matches membership in a list", () => {
      assert.deepEqual(matching([["priority", "in", [1, 3]]]), ["ada", "bob"]);
    });

    it("matches membership in a list naming an unset value", () => {
      assert.deepEqual(matching([["priority", "in", [null, 3]]]), [
        "bob",
        "cleo",
      ]);
    });

    // A list without null leaves the rows that have no value at all outside it, so excluding
    // the list keeps them.
    it("matches exclusion from a list, missing values included", () => {
      assert.deepEqual(matching([["priority", "not_in", [1]]]), [
        "bob",
        "cleo",
      ]);
    });

    it("matches exclusion from a list naming an unset value", () => {
      assert.deepEqual(matching([["priority", "not_in", [null, 1]]]), ["bob"]);
    });

    it("matches every predicate of a filter and no fewer", () => {
      const filter = [
        ["priority", "!=", null],
        ["username", "==", "bob"],
      ];

      assert.deepEqual(matching(filter), ["bob"]);
    });

    it("matches every row for a filter holding nothing", () => {
      assert.deepEqual(matching([]), ["ada", "bob", "cleo"]);
    });
  });

  describe("matches() - disjunctions", () => {
    it("matches either alternative", () => {
      const filter = [{or: [[["priority", "==", 1]], [["count", "==", 2]]]}];

      assert.deepEqual(matching(filter), ["ada", "bob"]);
    });

    it("matches a conjunction inside an alternative", () => {
      const filter = [
        {
          or: [
            [
              ["count", ">=", 2],
              ["priority", "==", 3],
            ],
            [["username", "==", "ada"]],
          ],
        },
      ];

      assert.deepEqual(matching(filter), ["ada", "bob"]);
    });

    it("matches a grouped disjunction inside a conjunction", () => {
      const filter = [
        ["count", ">=", 2],
        {or: [[["priority", "==", 1]], [["username", "==", "cleo"]]]},
      ];

      assert.deepEqual(matching(filter), ["cleo"]);
    });

    it("matches a nested disjunction", () => {
      const filter = [
        {
          or: [
            [["count", "==", 1]],
            [
              ["count", ">=", 2],
              {or: [[["priority", "==", 3]], [["username", "==", "cleo"]]]},
            ],
          ],
        },
      ];

      assert.deepEqual(matching(filter), ["ada", "bob", "cleo"]);
    });

    // An ordering comparison passes over a missing value, and the other alternative still holds -
    // null means inside a disjunction what it means outside one.
    it("passes an unset value to the other alternative", () => {
      const filter = [{or: [[["priority", ">", 1]], [["count", "==", 3]]]}];

      assert.deepEqual(matching(filter), ["bob", "cleo"]);
    });

    it("matches an unset value through equality in an alternative", () => {
      const filter = [{or: [[["priority", "==", null]], [["count", "==", 1]]]}];

      assert.deepEqual(matching(filter), ["ada", "cleo"]);
    });

    it("matches a disjunction beside the conjuncts around it", () => {
      const filter = [
        ["count", ">=", 2],
        {or: [[["priority", "==", 3]], [["username", "==", "cleo"]]]},
      ];

      assert.deepEqual(matching(filter), ["bob", "cleo"]);
    });

    it("matches nothing when no alternative holds", () => {
      const filter = [{or: [[["priority", "==", 5]], [["count", "==", 9]]]}];

      assert.deepEqual(matching(filter), []);
    });
  });

  describe("matches() - ordering comparisons", () => {
    const dated = {
      first: {
        held_at: "2026-03-01T10:00:00.000000Z",
        rating: 1.5,
        released_on: "2026-03-01",
        username: "ada",
      },
      second: {
        held_at: "2027-06-01T10:00:00.000000Z",
        rating: 4.5,
        released_on: "2027-06-01",
        username: "bob",
      },
      third: {
        held_at: null,
        rating: null,
        released_on: null,
        username: "cleo",
      },
    };

    const matchingDated = (filter) =>
      Object.values(dated)
        .filter((row) => matches(row, filter))
        .map((row) => row.username);

    it("matches values above a bound", () => {
      assert.deepEqual(matchingDated([["rating", ">", 1.5]]), ["bob"]);
    });

    it("matches values at or above a bound", () => {
      assert.deepEqual(matchingDated([["rating", ">=", 1.5]]), ["ada", "bob"]);
    });

    it("matches values below a bound", () => {
      assert.deepEqual(matchingDated([["rating", "<", 4.5]]), ["ada"]);
    });

    it("matches values at or below a bound", () => {
      assert.deepEqual(matchingDated([["rating", "<=", 4.5]]), ["ada", "bob"]);
    });

    // Untyped, a date compares by its characters, which orders it rightly within years 0 to 9999
    // - one spelling per day, at one width. Past those years the declared type has to say it is a
    // date, which "run() - dates and datetimes of any year" covers.
    it("compares dates", () => {
      const filter = [["released_on", ">=", "2027-01-01"]];

      assert.deepEqual(matchingDated(filter), ["bob"]);
    });

    it("compares datetimes", () => {
      const filter = [["held_at", "<", "2027-01-01T00:00:00.000000Z"]];

      assert.deepEqual(matchingDated(filter), ["ada"]);
    });

    // An ordering line has no place to put a value that is not there, so a comparison passes
    // over the rows that have none - unlike the equality family, which counts them.
    it("passes over an unset attribute, whichever way the comparison points", () => {
      assert.deepEqual(matchingDated([["rating", ">", 0]]), ["ada", "bob"]);
      assert.deepEqual(matchingDated([["rating", "<", 100]]), ["ada", "bob"]);
    });

    // A declared attribute can be named like another attribute plus _sort, so a field of that
    // name says nothing about the other attribute's type.
    it("compares a number by itself beside an attribute named like a sort key", () => {
      const rows = [
        {rating: 1.5, rating_sort: "z", username: "ada"},
        {rating: 4.5, rating_sort: "a", username: "bob"},
      ];

      const usernames = rows
        .filter((row) => matches(row, [["rating", ">", 2]]))
        .map((row) => row.username);

      assert.deepEqual(usernames, ["bob"]);
    });
  });

  describe("run()", () => {
    const PROJECT = "MyApp.Project";
    const TASK = "MyApp.Task";
    const USER = "MyApp.User";

    const term = (overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity: TASK,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const titles = (nodes) => nodes.map((node) => node.row.title);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [PROJECT]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            relationships: {
              owner: {toMany: false, type: USER},
              tasks: {toMany: true, type: TASK},
            },
            serverOnly: [],
          },
          [TASK]: {
            attributes: {
              id: "id",
              position: "integer",
              priority: "enum",
              title: "string",
            },
            enumValues: {priority: ["low", "medium", "high"]},
            relationships: {owner: {toMany: false, type: USER}},
            serverOnly: [],
          },
          [USER]: {
            attributes: {email: "string", id: "id"},
            enumValues: {},
            relationships: {manager: {toMany: false, type: USER}},
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();
    });

    describe("ordering", () => {
      beforeEach(() => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 3, title: "bob"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 2, title: "ada"});
        LocalDatabase.putRow(TASK, {id: "t3", position: 1, title: "cleo"});
      });

      it("orders by an attribute", () => {
        const ordered = term({
          sort: [
            ["position", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), [
          "cleo",
          "ada",
          "bob",
        ]);
      });

      it("orders by an attribute descending", () => {
        const ordered = term({
          sort: [
            ["position", "desc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), [
          "bob",
          "ada",
          "cleo",
        ]);
      });

      // Ascending or descending, they go at the end, which is where the database puts them - a page
      // reading its own rows shows them where the server would have.
      it("places missing values last when ascending", () => {
        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "ada"});
        LocalDatabase.putRow(TASK, {id: "t2", position: null, title: "bob"});

        const ordered = term({
          sort: [
            ["position", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), ["ada", "bob"]);
      });

      it("places missing values last when descending", () => {
        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "ada"});
        LocalDatabase.putRow(TASK, {id: "t2", position: null, title: "bob"});

        const ordered = term({
          sort: [
            ["position", "desc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), ["ada", "bob"]);
      });

      // The rows tie on the first key, so the second decides between them.
      it("orders by each key in turn", () => {
        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {id: "t1", position: 7, title: "eve"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 7, title: "dana"});

        const ordered = term({
          sort: [
            ["position", "asc"],
            ["title", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), ["dana", "eve"]);
      });

      // The key the ingest derived carries the practical order, which the bytes do not: an
      // uppercase letter sorts before every lowercase one, and a diacritic after all of them.
      it("orders a string by the key derived from it", () => {
        LocalDatabase.reset();

        LocalDatabase.putRow(TASK, {id: "t1", title: "Zoe", title$sort: "zoe"});
        LocalDatabase.putRow(TASK, {id: "t2", title: "ada", title$sort: "ada"});

        LocalDatabase.putRow(TASK, {
          id: "t3",
          title: "Ödön",
          title$sort: "odon",
        });

        LocalDatabase.putRow(TASK, {id: "t4", title: "bob", title$sort: "bob"});

        const ordered = term({
          sort: [
            ["title", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), [
          "ada",
          "bob",
          "Ödön",
          "Zoe",
        ]);
      });

      // A declared attribute can be named like another attribute plus _sort, so a field of that
      // name is never read as the other attribute's key.
      it("orders a number by itself beside an attribute named like a sort key", () => {
        LocalDatabase.reset();

        LocalDatabase.putRow(TASK, {
          id: "t1",
          position: 2,
          position_sort: "a",
          title: "bob",
        });

        LocalDatabase.putRow(TASK, {
          id: "t2",
          position: 1,
          position_sort: "b",
          title: "ada",
        });

        const ordered = term({
          sort: [
            ["position", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), ["ada", "bob"]);
      });

      // Two values sharing a key are settled by themselves, the way the database settles them
      // with the column behind the companion.
      it("settles a tie on the derived key by the value itself", () => {
        LocalDatabase.reset();

        LocalDatabase.putRow(TASK, {id: "t1", title: "zoe", title$sort: "zoe"});
        LocalDatabase.putRow(TASK, {id: "t2", title: "Zoe", title$sort: "zoe"});

        const ordered = term({
          sort: [
            ["title", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), ["Zoe", "zoe"]);
      });

      // JavaScript's < puts a character above U+FFFF before U+E000 to U+FFFF, the server after.
      it("orders a character above U+FFFF after one from U+E000 to U+FFFF", () => {
        LocalDatabase.reset();

        LocalDatabase.putRow(TASK, {id: "t1", title: "😀", title$sort: "😀"});

        LocalDatabase.putRow(TASK, {
          id: "t2",
          title: "\uFFFD",
          title$sort: "\uFFFD",
        });

        const ordered = term({
          sort: [
            ["title", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), ["\uFFFD", "😀"]);
      });

      // An id orders by its characters, as the server's Ordering does, where a string's derived
      // key would fold the letter case two ids differ in.
      it("orders ids that differ only in letter case by their characters", () => {
        LocalDatabase.reset();

        LocalDatabase.putRow(TASK, {
          id: "02y1zRviSAYGVwSyzxs4qa",
          title: "lower",
        });
        LocalDatabase.putRow(TASK, {
          id: "02y1zRviSAYGVwSyzxs4qA",
          title: "upper",
        });

        assert.deepEqual(titles(QueryKernel.run(term())), ["upper", "lower"]);
      });
    });

    describe("ordering enums", () => {
      beforeEach(() => {
        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {id: "t1", priority: "medium", title: "a"});
        LocalDatabase.putRow(TASK, {id: "t2", priority: "high", title: "b"});
        LocalDatabase.putRow(TASK, {id: "t3", priority: "low", title: "c"});
        LocalDatabase.putRow(TASK, {id: "t4", title: "d"});
      });

      // Declared, alphabetical and reverse-alphabetical are three different sequences for these
      // values, so an order that matches the declared one matches it on purpose.
      it("orders by the declared position, not the label", () => {
        const ordered = term({
          sort: [
            ["priority", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), [
          "c",
          "a",
          "b",
          "d",
        ]);
      });

      it("orders by the declared position descending", () => {
        const ordered = term({
          sort: [
            ["priority", "desc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), [
          "b",
          "a",
          "c",
          "d",
        ]);
      });

      it("settles a tie on an enum by the next key", () => {
        LocalDatabase.putRow(TASK, {id: "t5", priority: "medium", title: "e"});
        LocalDatabase.putRow(TASK, {id: "t6", priority: "medium", title: "f"});

        const ordered = term({
          sort: [
            ["priority", "asc"],
            ["title", "asc"],
            ["id", "asc"],
          ],
        });

        assert.deepEqual(titles(QueryKernel.run(ordered)), [
          "c",
          "a",
          "e",
          "f",
          "b",
          "d",
        ]);
      });
    });

    describe("view bounds", () => {
      beforeEach(() => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "ada"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 2, title: "bob"});
        LocalDatabase.putRow(TASK, {id: "t3", position: 3, title: "cleo"});
      });

      it("takes at most as many rows as take sets", () => {
        assert.deepEqual(titles(QueryKernel.run(term({take: 2}))), [
          "ada",
          "bob",
        ]);
      });

      it("skips as many rows as skip sets", () => {
        assert.deepEqual(titles(QueryKernel.run(term({skip: 1}))), [
          "bob",
          "cleo",
        ]);
      });

      it("skips before it takes", () => {
        const bounded = term({skip: 1, take: 1});

        assert.deepEqual(titles(QueryKernel.run(bounded)), ["bob"]);
      });

      it("reads a bound held as a BigInt", () => {
        const bounded = term({skip: 1n, take: 9007199254740993n});

        assert.deepEqual(titles(QueryKernel.run(bounded)), ["bob", "cleo"]);
      });
    });

    describe("terminals", () => {
      beforeEach(() => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "ada"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 2, title: "bob"});
      });

      it("returns the first row of a single-result query", () => {
        const single = term({cardinality: "one"});

        assert.equal(QueryKernel.run(single).row.title, "ada");
      });

      it("returns nothing for a single-result query matching no row", () => {
        const single = term({
          cardinality: "one",
          filter: [["title", "==", "nobody"]],
        });

        assert.isNull(QueryKernel.run(single));
      });

      it("returns how many rows match", () => {
        const counting = term({
          cardinality: "count",
          filter: [["position", ">", 1]],
        });

        assert.equal(QueryKernel.run(counting), 1);
      });

      // A count counts what the query evaluates to, so a bounded query counts what its bounds
      // leave rather than what its filter matched.
      it("counts what the view bounds leave", () => {
        const counting = term({cardinality: "count", take: 1});

        assert.equal(QueryKernel.run(counting), 1);
      });
    });

    describe("includes", () => {
      const projectTerm = (include) =>
        term({entity: PROJECT, include: include});

      const subTerm = (overrides = {}) =>
        Object.assign(
          {
            cardinality: "set",
            entity: TASK,
            filter: [],
            include: {},
            skip: null,
            sort: [["id", "asc"]],
            take: null,
          },
          overrides,
        );

      beforeEach(() => {
        LocalDatabase.putRow(PROJECT, {
          id: "p1",
          name: "Website",
          owner_id: "u1",
        });

        LocalDatabase.putRow(USER, {email: "ada@example.com", id: "u1"});
      });

      it("fills a to-one relationship with the row its reference names", () => {
        const [node] = QueryKernel.run(
          projectTerm({owner: subTerm({entity: USER})}),
        );

        assert.equal(node.includes.owner.row.email, "ada@example.com");
      });

      it("fills a to-one relationship holding nothing with nothing", () => {
        LocalDatabase.putRow(PROJECT, {
          id: "p2",
          name: "Launch",
          owner_id: null,
        });

        const nodes = QueryKernel.run(
          projectTerm({owner: subTerm({entity: USER})}),
        );

        assert.isNull(nodes[1].includes.owner);
      });

      it("fills a to-many relationship with the rows the pairs name", () => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "ada"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 2, title: "bob"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2"]);

        const [node] = QueryKernel.run(projectTerm({tasks: subTerm()}));

        assert.deepEqual(titles(node.includes.tasks), ["ada", "bob"]);
      });

      it("fills a to-many relationship holding no pairs with an empty list", () => {
        const [node] = QueryKernel.run(projectTerm({tasks: subTerm()}));

        assert.deepEqual(node.includes.tasks, []);
      });

      // A fill arrives in pieces, so a parent can be told about a child before the child lands.
      it("passes over a pair naming a row the database does not hold", () => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "ada"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t_missing"]);

        const [node] = QueryKernel.run(projectTerm({tasks: subTerm()}));

        assert.deepEqual(titles(node.includes.tasks), ["ada"]);
      });

      it("matches a to-many include's own filter", () => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "kept"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 2, title: "dropped"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2"]);

        const include = {
          tasks: subTerm({filter: [["title", "==", "kept"]]}),
        };

        const [node] = QueryKernel.run(projectTerm(include));

        assert.deepEqual(titles(node.includes.tasks), ["kept"]);
      });

      it("matches a disjunction in a to-many include's own filter", () => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 1, title: "apple"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 2, title: "banana"});
        LocalDatabase.putRow(TASK, {id: "t3", position: 3, title: "cherry"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2", "t3"]);

        const filter = [
          {or: [[["title", "==", "apple"]], [["title", "==", "cherry"]]]},
        ];

        const include = {tasks: subTerm({filter: filter})};

        const [node] = QueryKernel.run(projectTerm(include));

        assert.deepEqual(titles(node.includes.tasks), ["apple", "cherry"]);
      });

      it("orders and bounds a to-many include by its own clauses", () => {
        LocalDatabase.putRow(TASK, {id: "t1", position: 3, title: "cherry"});
        LocalDatabase.putRow(TASK, {id: "t2", position: 1, title: "apple"});
        LocalDatabase.putRow(TASK, {id: "t3", position: 2, title: "banana"});
        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1", "t2", "t3"]);

        const include = {
          tasks: subTerm({
            sort: [
              ["position", "asc"],
              ["id", "asc"],
            ],
            take: 2,
          }),
        };

        const [node] = QueryKernel.run(projectTerm(include));

        assert.deepEqual(titles(node.includes.tasks), ["apple", "banana"]);
      });

      it("fills what an include includes, two levels down", () => {
        LocalDatabase.putRow(TASK, {
          id: "t1",
          owner_id: "u1",
          position: 1,
          title: "ada",
        });

        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1"]);

        const include = {
          tasks: subTerm({include: {owner: subTerm({entity: USER})}}),
        };

        const [node] = QueryKernel.run(projectTerm(include));
        const [task] = node.includes.tasks;

        assert.equal(task.includes.owner.row.id, "u1");
      });

      it("fills what an include includes, three levels down", () => {
        LocalDatabase.putRow(TASK, {
          id: "t1",
          owner_id: "u2",
          position: 1,
          title: "ada",
        });

        LocalDatabase.putRow(USER, {
          email: "bob@example.com",
          id: "u2",
          manager_id: "u1",
        });

        LocalDatabase.replaceFacts(PROJECT, "tasks", "p1", ["t1"]);

        const include = {
          tasks: subTerm({
            include: {
              owner: subTerm({
                entity: USER,
                include: {manager: subTerm({entity: USER})},
              }),
            },
          }),
        };

        const [node] = QueryKernel.run(projectTerm(include));
        const [task] = node.includes.tasks;

        assert.equal(task.includes.owner.includes.manager.row.id, "u1");
      });

      it("leaves a node's includes empty when the query asked for none", () => {
        const [node] = QueryKernel.run(projectTerm({}));

        assert.deepEqual(node.includes, {});
      });
    });
  });

  describe("runIds()", () => {
    const PROJECT = "MyApp.Project";
    const TASK = "MyApp.Task";

    const term = (overrides = {}) => ({
      cardinality: "set",
      entity: TASK,
      filter: [["title", "==", "ada"]],
      include: {},
      skip: null,
      sort: [["id", "asc"]],
      take: 1,
      ...overrides,
    });

    const ids = (nodes) => nodes.map((node) => node.row.id);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [PROJECT]: {
            attributes: {id: "id"},
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
          [TASK]: {
            attributes: {id: "id", title: "string"},
            enumValues: {},
            relationships: {project: {toMany: false, type: PROJECT}},
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();

      LocalDatabase.putRow(PROJECT, {id: "p1"});
      LocalDatabase.putRow(TASK, {id: "t1", project_id: "p1", title: "ada"});
      LocalDatabase.putRow(TASK, {id: "t2", project_id: null, title: "bob"});
    });

    it("answers the rows of the given ids in their order, matching or not", () => {
      assert.deepEqual(ids(QueryKernel.runIds(term(), ["t2", "t1"])), [
        "t2",
        "t1",
      ]);
    });

    it("leaves out a row that isn't held", () => {
      assert.deepEqual(ids(QueryKernel.runIds(term(), ["t9", "t1"])), ["t1"]);
    });

    it("fills what the term includes", () => {
      const including = term({
        include: {project: {...term(), entity: PROJECT, filter: []}},
      });

      const [node] = QueryKernel.runIds(including, ["t1"]);

      assert.equal(node.includes.project.row.id, "p1");
    });

    it("answers one node for a query of one row", () => {
      const node = QueryKernel.runIds(term({cardinality: "one"}), ["t2"]);

      assert.equal(node.row.id, "t2");
    });

    it("answers null for a query of one row with none held", () => {
      assert.isNull(QueryKernel.runIds(term({cardinality: "one"}), ["t9"]));
    });

    describe("with own ids", () => {
      const sorted = (overrides = {}) =>
        term({
          filter: [["title", "!=", "gone"]],
          sort: [
            ["title", "asc"],
            ["id", "asc"],
          ],
          take: null,
          ...overrides,
        });

      const answer = (queried, rootIds, ...ownIds) =>
        ids(QueryKernel.runIds(queried, rootIds, new Set(ownIds)));

      beforeEach(() => {
        LocalDatabase.putRow(TASK, {id: "t3", title: "cleo"});
        LocalDatabase.putRow(TASK, {id: "t4", title: "dan"});
        LocalDatabase.putRow(TASK, {id: "t5", title: "gone"});
      });

      it("puts a matching own row where the order has it", () => {
        assert.deepEqual(answer(sorted(), ["t1", "t3"], "t2"), [
          "t1",
          "t2",
          "t3",
        ]);
      });

      it("puts an own row ordered after every other last", () => {
        assert.deepEqual(answer(sorted(), ["t1", "t3"], "t4"), [
          "t1",
          "t3",
          "t4",
        ]);
      });

      it("moves an own row of the answer to where the order has it now", () => {
        assert.deepEqual(answer(sorted(), ["t3", "t1", "t2"], "t3"), [
          "t1",
          "t2",
          "t3",
        ]);
      });

      it("leaves out an own row that doesn't match", () => {
        assert.deepEqual(answer(sorted(), ["t1", "t5"], "t5"), ["t1"]);
      });

      it("leaves out an own row that isn't held", () => {
        assert.deepEqual(answer(sorted(), ["t1", "t9"], "t9"), ["t1"]);
      });

      it("keeps a listed row that doesn't match when it isn't an own one", () => {
        assert.deepEqual(answer(sorted(), ["t1", "t5"], "t2"), [
          "t1",
          "t2",
          "t5",
        ]);
      });

      it("lets a new row push the last one out of a full window", () => {
        const page = sorted({take: 2});

        assert.deepEqual(answer(page, ["t1", "t3"], "t2"), ["t1", "t2"]);
      });

      it("leaves out a new row past the end of a full window", () => {
        const page = sorted({take: 2});

        assert.deepEqual(answer(page, ["t1", "t2"], "t4"), ["t1", "t2"]);
      });

      it("leaves out a new row past the end of a full window one row left", () => {
        const page = sorted({take: 2});

        assert.deepEqual(answer(page, ["t1", "t5"], "t4", "t5"), ["t1"]);
      });

      it("takes a new row past the end of a window that isn't full", () => {
        const page = sorted({take: 3});

        assert.deepEqual(answer(page, ["t1", "t2"], "t4"), ["t1", "t2", "t4"]);
      });

      it("leaves out a new row ahead of the rows a window skips to", () => {
        const page = sorted({skip: 1, take: 5});

        assert.deepEqual(answer(page, ["t2", "t3"], "t1"), ["t2", "t3"]);
      });

      it("leaves out a new row after only a moved one in a window that skips", () => {
        const page = sorted({skip: 1, take: 5});

        assert.deepEqual(answer(page, ["t1", "t3"], "t1", "t2"), ["t1", "t3"]);
      });

      it("takes a new row among the rows a window skips to", () => {
        const page = sorted({skip: 1, take: 5});

        assert.deepEqual(answer(page, ["t2", "t4"], "t3"), ["t2", "t3", "t4"]);
      });

      it("leaves out a new row one left out ahead of it moves past a window that skips", () => {
        const page = sorted({skip: 1, take: 2});

        assert.deepEqual(answer(page, ["t2", "t4"], "t1", "t3"), ["t2", "t4"]);
      });

      it("takes a new row one left out ahead of it leaves in a window that skips", () => {
        const page = sorted({skip: 1, take: 3});

        assert.deepEqual(answer(page, ["t2", "t4"], "t1", "t3"), [
          "t2",
          "t3",
          "t4",
        ]);
      });

      it("keeps an own row of the answer at the edges of its window", () => {
        const page = sorted({skip: 1, take: 2});

        assert.deepEqual(answer(page, ["t2", "t3"], "t2", "t3"), ["t2", "t3"]);
      });

      it("answers a query of one row with the own row ordered first", () => {
        const first = sorted({cardinality: "one"});
        const node = QueryKernel.runIds(first, ["t2"], new Set(["t1"]));

        assert.equal(node.row.id, "t1");
      });

      it("answers null for a query of one row whose own row doesn't match", () => {
        const first = sorted({cardinality: "one"});

        assert.isNull(QueryKernel.runIds(first, ["t5"], new Set(["t5"])));
      });
    });
  });

  describe("runIds() - with what a page's render left out", () => {
    const AUTHOR = "MyApp.Author";
    const CHANNEL = "MyApp.Channel";
    const MEMBER = "MyApp.Member";
    const MESSAGE = "MyApp.Message";
    const NOTE = "MyApp.Note";
    const POST = "MyApp.Post";
    const ROOM = "MyApp.Room";
    const TAG = "MyApp.Tag";
    const TEAM = "MyApp.Team";
    const TOPIC = "MyApp.Topic";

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

    const ids = (nodes) => nodes.map((node) => node.row.id);

    // Every row is as the page brought it, but for the left out ones, the ones changed since and the
    // ones a pending write names, as for a page PageAnswers keeps.
    const pageRows = ({changed = [], leftOut = []}) => ({
      isAnswered: (type, id) =>
        ![...changed, ...leftOut].includes(`${type} ${id}`) &&
        !Overlay.names(type, id),
      isForeignInverse: () => false,
      isLeftOut: (type, id) =>
        leftOut.includes(`${type} ${id}`) && !Overlay.names(type, id),
    });

    const answer = (queried, rootIds, page, ownIds = []) =>
      QueryKernel.runIds(queried, rootIds, new Set(ownIds), [], pageRows(page));

    const included = (entity, id, include, page) =>
      answer(term(entity, {include}), [id], page)[0].includes;

    const message = (id, channelId, position) =>
      LocalDatabase.putRow(MESSAGE, {
        body: "message",
        channel_id: channelId,
        id,
        position,
      });

    const member = (id, channelId) => {
      LocalDatabase.putRow(MEMBER, {
        channel_id: channelId,
        id,
        nickname: id,
        score: 1,
      });

      LocalDatabase.addFact(TEAM, "mentors", "t1", id);
    };

    const update = (type, id, data) => {
      const batch = new Batch("tasks");

      batch.append({
        entity_id: id,
        entity_type: type,
        new_data: data,
        op: "update",
        stamp: 1_756_100_000_123 * 1000,
      });

      Overlay.push(batch);
    };

    beforeEach(() => {
      const model = structuredClone(derivedModel);

      // The posts a room's field leads to whose author is active.
      const activePosts = (name, cardinality) => ({
        query: {
          ...term(POST),
          cardinality,
          filter: [[["author", "active"], "==", true]],
          source: {chain: [name], owner: ROOM},
        },
      });

      const count = (definition) => ({
        definition,
        kind: "scalar",
        type: "integer",
        values: null,
      });

      model[AUTHOR].attributes.active = "boolean";

      Object.assign(model[ROOM].derived, {
        active_authored_count: count(activePosts("authored_messages", "count")),
        active_picked_count: count(activePosts("picked", "count")),
        active_post_count: count({
          query: {
            ...term(POST),
            cardinality: "count",
            source: {chain: ["active_posts"], owner: ROOM},
          },
        }),
        active_posts: {
          definition: activePosts("messages", "set"),
          entity: POST,
          kind: "set",
        },
      });

      // The notes having a tag named x, and the number of tags of those notes.
      Object.assign(model[TEAM].derived, {
        x_notes: {
          definition: {
            query: {
              ...term(NOTE),
              filter: [
                {
                  filter: [["c", "==", "x"]],
                  quantifier: "any",
                  source: ["tags"],
                },
              ],
              source: {chain: ["notes"], owner: TEAM},
            },
          },
          entity: NOTE,
          kind: "set",
        },
        x_note_tag_count: count({
          query: {
            ...term(TAG),
            cardinality: "count",
            source: {chain: ["x_notes", "tags"], owner: TEAM},
          },
        }),
      });

      model[NOTE].derived.tag_count = count({
        query: {
          ...term(TAG),
          cardinality: "count",
          source: {chain: ["tags"], owner: NOTE},
        },
      });

      model[CHANNEL].inverses.topic = {
        forward: "channel",
        reference: true,
        sort: [],
        toMany: false,
        type: TOPIC,
      };

      model[TEAM].derived.mentor_messages = {
        definition: {
          query: {
            ...term(MESSAGE),
            source: {chain: ["mentors", "channel", "messages"], owner: TEAM},
          },
        },
        entity: MESSAGE,
        kind: "set",
      };

      model[TOPIC] = {
        attributes: {id: "id"},
        derived: {},
        enumValues: {},
        inverses: {},
        relationships: {
          channel: {optional: true, toMany: false, type: CHANNEL},
        },
        serverOnly: [],
      };

      globalThis.Hologram.sync = {model};

      LocalDatabase.reset();
      Model.reset();
      Overlay.reset();

      LocalDatabase.putRow(CHANNEL, {id: "c1", name: "general"});
      LocalDatabase.putRow(CHANNEL, {id: "c2", name: "random"});

      message("a1", "c1", 1);
      message("a2", "c1", 2);
      message("a3", "c1", 3);
      message("b1", "c2", 1);
      message("b2", "c2", 2);

      LocalDatabase.putRow(TEAM, {id: "t1", name: "team"});
    });

    afterEach(() => {
      Overlay.reset();
    });

    it("leaves a row out of an included inverse set", () => {
      const {messages} = included(
        CHANNEL,
        "c1",
        {messages: term(MESSAGE)},
        {leftOut: [`${MESSAGE} a2`]},
      );

      assert.deepEqual(ids(messages), ["a1", "a3"]);
    });

    it("leaves a row out of an included set read by the filed ids", () => {
      LocalDatabase.putRow(ROOM, {id: "r1", name: "general"});
      LocalDatabase.putRow(TAG, {id: "g1"});
      LocalDatabase.putRow(TAG, {id: "g2"});
      LocalDatabase.replaceFacts(ROOM, "members", "r1", ["g1", "g2"]);

      const {members} = included(
        ROOM,
        "r1",
        {members: term(TAG)},
        {leftOut: [`${TAG} g1`]},
      );

      assert.deepEqual(ids(members), ["g2"]);
    });

    it("leaves a row out of an included inverse of one row", () => {
      LocalDatabase.putRow(TOPIC, {channel_id: "c1", id: "o1"});

      const topic = (...leftOut) =>
        included(CHANNEL, "c1", {topic: term(TOPIC)}, {leftOut}).topic;

      assert.isNull(topic(`${TOPIC} o1`));

      LocalDatabase.putRow(TOPIC, {channel_id: "c1", id: "o2"});

      assert.equal(topic(`${TOPIC} o1`).row.id, "o2");
    });

    it("leaves a row out of the rows a derived field holds, ahead of its bounds", () => {
      const {recent_messages: recentMessages} = included(
        CHANNEL,
        "c1",
        {recent_messages: term(MESSAGE)},
        {leftOut: [`${MESSAGE} a3`]},
      );

      assert.deepEqual(ids(recentMessages), ["a2", "a1"]);
    });

    it("leaves a row out of what a derived value is computed from", () => {
      const {message_count: messageCount} = included(
        CHANNEL,
        "c1",
        {message_count: null},
        {leftOut: [`${MESSAGE} a3`]},
      );

      assert.equal(messageCount, 2);
    });

    it("reads every held row under a row the page didn't answer with, when its ids are given", () => {
      const nodes = QueryKernel.runIds(
        term(CHANNEL, {include: {messages: term(MESSAGE)}}),
        ["c1", "c2"],
        new Set(),
        [],
        pageRows({leftOut: [`${MESSAGE} a2`, `${MESSAGE} b1`]}),
        ["c1"],
      );

      assert.deepEqual(
        nodes.map((node) => ids(node.includes.messages)),
        [
          ["a1", "a3"],
          ["b1", "b2"],
        ],
      );
    });

    it("reads every held row under a row that isn't answered", () => {
      const queried = term(CHANNEL, {
        include: {
          message_count: null,
          messages: term(MESSAGE),
          recent_messages: term(MESSAGE),
        },
      });

      const read = ({includes}) => [
        includes.message_count,
        ids(includes.messages),
        ids(includes.recent_messages),
      ];

      const nodes = answer(queried, ["c1", "c2"], {
        changed: [`${CHANNEL} c1`],
        leftOut: [`${MESSAGE} a3`, `${MESSAGE} b2`],
      });

      assert.deepEqual(nodes.map(read), [
        [3, ["a1", "a2", "a3"], ["a3", "a2"]],
        [1, ["b1"], ["b1"]],
      ]);
    });

    it("reads every held row under a row that isn't one of the given ids", () => {
      const queried = term(CHANNEL, {include: {message_count: null}});

      const nodes = answer(
        queried,
        ["c1"],
        {leftOut: [`${MESSAGE} a3`, `${MESSAGE} b2`]},
        ["c2"],
      );

      assert.deepEqual(
        nodes.map((node) => [node.row.id, node.includes.message_count]),
        [
          ["c1", 2],
          ["c2", 2],
        ],
      );
    });

    it("answers one node for a query of one row", () => {
      const queried = term(CHANNEL, {
        cardinality: "one",
        include: {message_count: null},
      });

      const node = answer(queried, ["c1"], {leftOut: [`${MESSAGE} a3`]});

      assert.equal(node.includes.message_count, 2);
    });

    it("leaves a row out of a nested include only when each row above is answered", () => {
      LocalDatabase.putRow(NOTE, {id: "n1", public: true, team_id: "t1"});
      LocalDatabase.putRow(TAG, {id: "g1"});
      LocalDatabase.putRow(TAG, {id: "g2"});
      LocalDatabase.replaceFacts(NOTE, "tags", "n1", ["g1", "g2"]);

      const tagIds = (...changed) => {
        const {notes} = included(
          TEAM,
          "t1",
          {notes: term(NOTE, {include: {tags: term(TAG)}})},
          {changed, leftOut: [`${TAG} g2`]},
        );

        return ids(notes[0].includes.tags);
      };

      assert.deepEqual(tagIds(), ["g1"]);
      assert.deepEqual(tagIds(`${NOTE} n1`), ["g1", "g2"]);
      assert.deepEqual(tagIds(`${TEAM} t1`), ["g1", "g2"]);
    });

    it("leaves a row out of any link of a derived field's source", () => {
      member("m1", "c1");
      member("m2", "c2");

      const count = (page) =>
        included(TEAM, "t1", {mentor_message_count: null}, page)
          .mentor_message_count;

      assert.equal(count({}), 5);
      assert.equal(count({leftOut: [`${MEMBER} m1`]}), 2);
      assert.equal(count({leftOut: [`${MESSAGE} a3`]}), 4);

      assert.equal(
        count({changed: [`${CHANNEL} c1`], leftOut: [`${MESSAGE} a3`]}),
        5,
      );

      assert.equal(
        count({changed: [`${MEMBER} m1`], leftOut: [`${MESSAGE} a3`]}),
        5,
      );
    });

    it("leaves a row out of a source that goes through a derived field", () => {
      LocalDatabase.putRow(ROOM, {id: "r1", name: "random"});

      for (const id of ["p1", "p2"]) {
        LocalDatabase.putRow(POST, {
          author_id: null,
          channel_id: "r1",
          id,
          pinned: false,
        });
      }

      const pickedCount = (...changed) =>
        included(
          ROOM,
          "r1",
          {picked_count: null},
          {changed, leftOut: [`${POST} p1`]},
        ).picked_count;

      assert.equal(pickedCount(), 1);
      assert.equal(pickedCount(`${ROOM} r1`), 2);
    });

    it("reads every held row under a derived field's row reached only through one that isn't answered", () => {
      const laterCounts = () => {
        const {mentor_messages: messages} = included(
          TEAM,
          "t1",
          {mentor_messages: term(MESSAGE, {include: {later_count: null}})},
          {changed: [`${MEMBER} m1`], leftOut: [`${MESSAGE} a3`]},
        );

        return messages.map(({includes, row}) => [
          row.id,
          includes.later_count,
        ]);
      };

      member("m1", "c1");

      assert.deepEqual(laterCounts(), [
        ["a1", 2],
        ["a2", 1],
        ["a3", 0],
      ]);

      member("m2", "c1");

      assert.deepEqual(laterCounts(), [
        ["a1", 1],
        ["a2", 0],
      ]);
    });

    it("leaves a row out of a derived value another row's one reads through a path", () => {
      member("m1", "c1");

      const channelLoad = (...changed) =>
        included(
          MEMBER,
          "m1",
          {channel_load: null},
          {changed, leftOut: [`${MESSAGE} a3`]},
        ).channel_load;

      assert.equal(channelLoad(), 2);
      assert.equal(channelLoad(`${CHANNEL} c1`), 3);
      assert.equal(channelLoad(`${MEMBER} m1`), 3);
    });

    it("sorts an included set by derived values computed without the left out rows", () => {
      member("m1", "c1");
      member("m2", "c2");

      const {mentors} = included(
        TEAM,
        "t1",
        {
          mentors: term(MEMBER, {
            sort: [
              ["recent_count", "desc"],
              ["id", "asc"],
            ],
          }),
        },
        {leftOut: [`${MESSAGE} a2`, `${MESSAGE} a3`]},
      );

      assert.deepEqual(ids(mentors), ["m2", "m1"]);
    });

    it("doesn't count a left out row among the ones a derived field skips", () => {
      for (const id of ["n1", "n2", "n3"]) {
        LocalDatabase.putRow(NOTE, {id, public: true, team_id: "t1"});
      }

      const secondNote = (...leftOut) =>
        included(TEAM, "t1", {second_note: term(NOTE)}, {leftOut}).second_note;

      assert.equal(secondNote().row.id, "n2");
      assert.equal(secondNote(`${NOTE} n1`).row.id, "n3");
    });

    describe("of a derived field filtering through other rows", () => {
      const page = {leftOut: [`${POST} p1`]};

      const activePosts = () =>
        ids(
          included(ROOM, "r1", {active_posts: term(POST)}, page).active_posts,
        );

      const value = (name) => included(ROOM, "r1", {[name]: null}, page)[name];

      beforeEach(() => {
        LocalDatabase.putRow(ROOM, {id: "r1", name: "general"});
        LocalDatabase.putRow(AUTHOR, {active: false, id: "u1"});
        LocalDatabase.putRow(AUTHOR, {active: true, id: "u2"});
        LocalDatabase.putRow(TAG, {c: "old", id: "g1"});

        for (const [id, authorId] of [
          ["p1", "u1"],
          ["p2", "u2"],
        ]) {
          LocalDatabase.putRow(POST, {
            author_id: authorId,
            channel_id: "r1",
            id,
            pinned: false,
          });
        }
      });

      it("keeps a left out row while a pending write names a type its path reaches", () => {
        update(AUTHOR, "u1", {active: true});

        assert.deepEqual(activePosts(), ["p1", "p2"]);
      });

      it("leaves the row out with no pending write", () => {
        LocalDatabase.putRow(AUTHOR, {active: true, id: "u1"});

        assert.deepEqual(activePosts(), ["p2"]);
      });

      it("leaves the row out while only writes of its own type are pending", () => {
        LocalDatabase.putRow(AUTHOR, {active: true, id: "u1"});
        update(POST, "p2", {pinned: true});

        assert.deepEqual(activePosts(), ["p2"]);
      });

      it("leaves the row out while only writes of a type it doesn't read are pending", () => {
        LocalDatabase.putRow(AUTHOR, {active: true, id: "u1"});
        update(TAG, "g1", {c: "new"});

        assert.deepEqual(activePosts(), ["p2"]);
      });

      it("keeps the row in a field built on one with such a filter", () => {
        LocalDatabase.putRow(AUTHOR, {active: true, id: "u1"});

        assert.equal(value("active_post_count"), 1);

        update(AUTHOR, "u2", {active: true});

        assert.equal(value("active_post_count"), 2);
      });

      it("keeps the rows another derived field reads for a field with such a filter", () => {
        LocalDatabase.putRow(AUTHOR, {active: true, id: "u1"});
        LocalDatabase.putRow(AUTHOR, {active: false, id: "u2"});

        assert.equal(value("active_authored_count"), 0);
        assert.equal(value("active_picked_count"), 0);

        update(AUTHOR, "u2", {active: false});

        assert.equal(value("active_authored_count"), 1);
        assert.equal(value("active_picked_count"), 1);
      });

      it("reads every held row under the rows of such a field while the write is pending", () => {
        LocalDatabase.putRow(NOTE, {id: "n1", public: true, team_id: "t1"});
        LocalDatabase.putRow(TAG, {c: "x", id: "g2"});
        LocalDatabase.putRow(TAG, {c: "old", id: "g3"});
        LocalDatabase.replaceFacts(NOTE, "tags", "n1", ["g1", "g2", "g3"]);

        // The note is on the page, and one of its tags isn't.
        const read = () => {
          const {x_note_tag_count: total, x_notes: notes} = included(
            TEAM,
            "t1",
            {
              x_note_tag_count: null,
              x_notes: term(NOTE, {
                include: {tag_count: null, tags: term(TAG)},
              }),
            },
            {leftOut: [`${TAG} g3`]},
          );

          return [
            total,
            notes[0].includes.tag_count,
            ids(notes[0].includes.tags),
          ];
        };

        assert.deepEqual(read(), [2, 2, ["g1", "g2"]]);

        update(TAG, "g1", {c: "x"});

        assert.deepEqual(read(), [3, 3, ["g1", "g2", "g3"]]);
      });

      it("keeps the row while a pending write names a type of a quantifier's set", () => {
        LocalDatabase.putRow(NOTE, {id: "n1", public: true, team_id: "t1"});
        LocalDatabase.addFact(NOTE, "tags", "n1", "g1");

        const count = () =>
          included(
            TEAM,
            "t1",
            {named_tag_count: null},
            {leftOut: [`${NOTE} n1`]},
          ).named_tag_count;

        LocalDatabase.putRow(TAG, {c: "team", id: "g1"});
        assert.equal(count(), 0);

        update(NOTE, "n2", {public: false});
        assert.equal(count(), 0);

        update(TAG, "g1", {c: "team"});
        assert.equal(count(), 1);
      });
    });

    it("keeps the row a to-one names", () => {
      LocalDatabase.putRow(AUTHOR, {id: "u1"});

      LocalDatabase.putRow(POST, {
        author_id: "u1",
        channel_id: null,
        id: "p1",
        pinned: false,
      });

      const {author} = included(
        POST,
        "p1",
        {author: term(AUTHOR)},
        {leftOut: [`${AUTHOR} u1`]},
      );

      assert.equal(author.row.id, "u1");
    });

    it("matches an include's filter over every held row", () => {
      const {messages} = included(
        CHANNEL,
        "c1",
        {
          messages: term(MESSAGE, {
            filter: [["later_count", "==", 1]],
            include: {later_count: null},
          }),
        },
        {leftOut: [`${MESSAGE} a3`]},
      );

      assert.deepEqual(ids(messages), ["a2"]);
      assert.equal(messages[0].includes.later_count, 0);
    });

    it("matches a derived field's filter over every held row", () => {
      LocalDatabase.putRow(NOTE, {id: "n1", public: true, team_id: "t1"});
      LocalDatabase.putRow(TAG, {c: "team", id: "g1"});
      LocalDatabase.addFact(NOTE, "tags", "n1", "g1");

      const {named_tag_count: namedTagCount} = included(
        TEAM,
        "t1",
        {named_tag_count: null},
        {leftOut: [`${TAG} g1`]},
      );

      assert.equal(namedTagCount, 1);
    });
  });

  describe("ownChanges()", () => {
    const COMMENT = "MyApp.Comment";
    const TASK = "MyApp.Task";

    const term = (overrides = {}) => ({
      cardinality: "set",
      entity: TASK,
      filter: [["done", "==", false]],
      include: {},
      skip: null,
      sort: [
        ["title", "asc"],
        ["id", "asc"],
      ],
      take: null,
      ...overrides,
    });

    const pushed = (write) => {
      const batch = new Batch("tasks");

      batch.append({
        entity_type: TASK,
        stamp: 1_756_100_000_123 * 1000,
        ...write,
      });
      Overlay.push(batch);

      return batch;
    };

    const update = (id, data) =>
      pushed({entity_id: id, new_data: data, op: "update"});

    // Batches are told apart by identity, which a deep comparison doesn't check.
    const assertSameBatches = (actual, expected) => {
      assert.lengthOf(actual, expected.length);

      expected.forEach((batch, index) =>
        assert.strictEqual(actual[index], batch),
      );
    };

    const changes = (queried, ids, ...batches) =>
      [...QueryKernel.ownChanges(queried, ids, batches).keys()].sort();

    beforeEach(() => {
      const entity = (attributes) => ({
        attributes,
        constraints: {},
        defaults: {},
        enumValues: {},
        frameworkFields: [],
        relationships: {},
        serverOnly: [],
      });

      globalThis.Hologram.sync = {
        lazyTypes: [],
        model: {
          [COMMENT]: {
            ...entity({id: "id", hidden: "boolean"}),
            relationships: {task: {toMany: false, type: TASK}},
          },
          [TASK]: {
            ...entity({done: "boolean", id: "id", title: "string"}),
            inverses: {
              comments: {
                forward: "task",
                reference: true,
                sort: [],
                toMany: true,
                type: COMMENT,
              },
            },
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();
      Overlay.reset();

      LocalDatabase.markAllSynced();

      LocalDatabase.putRow(TASK, {done: false, id: "t1", title: "ada"});
      LocalDatabase.putRow(TASK, {done: false, id: "t2", title: "bob"});
      LocalDatabase.putRow(TASK, {done: true, id: "t3", title: "cleo"});
    });

    afterEach(() => {
      Overlay.reset();
    });

    it("answers a row out of the answer the writes make match", () => {
      const batch = update("t3", {done: false});

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), ["t3"]);
    });

    it("answers a row the writes create", () => {
      const batch = pushed({
        entity_id: "t4",
        new_data: {done: false, title: "dan"},
        op: "create",
      });

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), ["t4"]);
    });

    it("answers a row of the answer the writes make match no more", () => {
      const batch = update("t1", {done: true});

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), ["t1"]);
    });

    it("answers a row of the answer the writes delete", () => {
      const batch = pushed({entity_id: "t1", op: "delete"});

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), ["t1"]);
    });

    it("answers a row of the answer the writes order elsewhere", () => {
      const batch = update("t1", {title: "zoe"});

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), ["t1"]);
    });

    it("passes over a row out of the answer that matches without the writes", () => {
      const batch = update("t2", {title: "bobby"});

      assert.deepEqual(changes(term(), ["t1"], batch), []);
    });

    it("passes over a row of the answer that doesn't match without the writes", () => {
      const batch = update("t3", {title: "cleopatra"});

      assert.deepEqual(changes(term(), ["t1", "t3"], batch), []);
    });

    it("passes over a write that changes no place", () => {
      const batch = update("t1", {title: "ada"});

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), []);
    });

    it("compares over the writes of the other batches", () => {
      update("t3", {done: false});
      const batch = update("t3", {done: false});

      assert.deepEqual(changes(term(), ["t1", "t2"], batch), []);
    });

    it("passes over a row out of the answer moved into its window", () => {
      const batch = update("t2", {title: "aa"});
      const page = term({take: 1});

      assert.deepEqual(changes(page, ["t1"], batch), []);
    });

    it("answers the batches changing each row", () => {
      const first = update("t1", {done: true});
      const second = update("t3", {done: false});

      const changed = QueryKernel.ownChanges(
        term(),
        ["t1", "t2"],
        [first, second],
      );

      assert.deepEqual([...changed.keys()].sort(), ["t1", "t3"]);
      assertSameBatches(changed.get("t1"), [first]);
      assertSameBatches(changed.get("t3"), [second]);
    });

    it("answers the first of the batches making the same change, and no unrelated one", () => {
      const first = update("t3", {done: false});
      const second = update("t3", {done: false});
      const third = update("t1", {title: "abe"});

      const changed = QueryKernel.ownChanges(
        term(),
        ["t1", "t2"],
        [first, second, third],
      );

      assert.deepEqual([...changed.keys()].sort(), ["t1", "t3"]);
      assertSameBatches(changed.get("t1"), [third]);
      assertSameBatches(changed.get("t3"), [first]);
    });

    it("answers a batch moving a row that a later one moves again", () => {
      const batches = [
        update("t1", {title: "yan"}),
        pushed({
          entity_id: "t1",
          new_data: {title: "zoe"},
          op: "update",
          stamp: 1_756_100_000_124 * 1000,
        }),
      ];

      const changed = QueryKernel.ownChanges(term(), ["t1", "t2"], batches);

      assert.deepEqual([...changed.keys()], ["t1"]);
      assertSameBatches(changed.get("t1"), batches);
    });

    it("answers a row a write to a related row changes", () => {
      LocalDatabase.putRow(COMMENT, {hidden: false, id: "c1", task_id: "t1"});

      const batch = pushed({
        entity_id: "c1",
        entity_type: COMMENT,
        new_data: {hidden: true},
        op: "update",
      });

      const queried = term({
        filter: [
          {
            filter: [["hidden", "==", true]],
            quantifier: "none",
            source: ["comments"],
          },
        ],
      });

      assert.deepEqual(changes(queried, ["t1"], batch), ["t1"]);
    });

    // The browser holds only some comments, so what a filter asks of them is told only as far as the
    // held ones settle it.
    describe("over related rows of a lazy type", () => {
      const quantified = (quantifier, filter = [["hidden", "==", true]]) => ({
        filter,
        quantifier,
        source: ["comments"],
      });

      const commented = (quantifier, overrides = {}) =>
        term({filter: [quantified(quantifier)], ...overrides});

      const create = (id, data, type = TASK) =>
        pushed({
          entity_id: id,
          entity_type: type,
          new_data: data,
          op: "create",
        });

      const updateLater = (id, data) =>
        pushed({
          entity_id: id,
          new_data: data,
          op: "update",
          stamp: 1_756_100_000_124 * 1000,
        });

      const comment = (id, taskId, hidden) =>
        LocalDatabase.putRow(COMMENT, {hidden, id, task_id: taskId});

      beforeEach(() => {
        globalThis.Hologram.sync.lazyTypes = [COMMENT];

        LocalDatabase.reset();
        LocalDatabase.markAllSynced();

        LocalDatabase.putRow(TASK, {done: false, id: "t1", title: "ada"});
        LocalDatabase.putRow(TASK, {done: false, id: "t2", title: "bob"});
        LocalDatabase.putRow(TASK, {done: false, id: "t3", title: "cleo"});
      });

      it("passes over a row whose none can fail by one not held", () => {
        comment("c1", "t3", true);
        const batch = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          op: "delete",
        });

        assert.deepEqual(changes(commented("none"), ["t1", "t2"], batch), []);
      });

      it("answers a row whose none holds by the held ones when their type isn't lazy", () => {
        globalThis.Hologram.sync.lazyTypes = [];

        comment("c1", "t3", true);
        const batch = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          op: "delete",
        });

        assert.deepEqual(changes(commented("none"), ["t1", "t2"], batch), [
          "t3",
        ]);
      });

      it("passes over a row whose none can fail by one of a type not synced yet", () => {
        globalThis.Hologram.sync.lazyTypes = [];

        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {done: false, id: "t3", title: "cleo"});

        comment("c1", "t3", true);
        const batch = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          op: "delete",
        });

        assert.deepEqual(changes(commented("none"), [], batch), []);
      });

      it("answers a row of the answer whose none a held one fails", () => {
        const batch = create("c1", {hidden: true, task_id: "t1"}, COMMENT);

        assert.deepEqual(changes(commented("none"), ["t1"], batch), ["t1"]);
      });

      it("passes over a row whose all can fail by one not held", () => {
        comment("c1", "t3", false);

        const batch = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          new_data: {hidden: true},
          op: "update",
        });

        assert.deepEqual(changes(commented("all"), ["t1", "t2"], batch), []);
      });

      it("answers a row of the answer whose all a held one fails", () => {
        comment("c1", "t1", true);

        const batch = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          new_data: {hidden: false},
          op: "update",
        });

        assert.deepEqual(changes(commented("all"), ["t1"], batch), ["t1"]);
      });

      it("passes over a row of the answer whose any can hold by one not held", () => {
        comment("c1", "t1", true);
        const batch = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          op: "delete",
        });

        assert.deepEqual(changes(commented("any"), ["t1"], batch), []);
      });

      it("answers a row whose any a held one satisfies", () => {
        const batch = create("c1", {hidden: true, task_id: "t3"}, COMMENT);

        assert.deepEqual(changes(commented("any"), ["t1", "t2"], batch), [
          "t3",
        ]);
      });

      it("answers a row whose any a held one satisfies, in a window", () => {
        const batch = create("c1", {hidden: true, task_id: "t2"}, COMMENT);

        assert.deepEqual(
          changes(commented("any", {take: 5}), ["t1", "t3"], batch),
          ["t2"],
        );
      });

      const createAndRename = () => {
        const batch = new Batch("tasks");
        const stamp = 1_756_100_000_123 * 1000;

        batch.append({
          entity_id: "c1",
          entity_type: COMMENT,
          new_data: {hidden: true, task_id: "t3"},
          op: "create",
          stamp,
        });

        batch.append({
          entity_id: "t3",
          entity_type: TASK,
          new_data: {title: "aa"},
          op: "update",
          stamp,
        });

        Overlay.push(batch);

        return batch;
      };

      it("passes over a row that may have been skipped and that the writes also move", () => {
        const queried = commented("any", {skip: 1, take: 2});

        assert.deepEqual(changes(queried, ["t1", "t2"], createAndRename()), []);
      });

      it("answers a row that may have matched and that the writes also move into a window that skips none", () => {
        const queried = commented("any", {take: 2});

        assert.deepEqual(changes(queried, ["t1", "t2"], createAndRename()), [
          "t3",
        ]);
      });

      it("answers a row the writes create, which no row out of the browser names", () => {
        const batch = create("t4", {done: false, title: "dan"});

        assert.deepEqual(
          changes(commented("none"), ["t1", "t2", "t3"], batch),
          ["t4"],
        );
      });

      it("answers a created row another batch makes match once the create is confirmed", () => {
        const created = create("t4", {done: true, title: "dan"});
        Overlay.promote(created, {}, {});

        const updated = updateLater("t4", {done: false});

        const queried = term({
          filter: [quantified("none"), ["done", "==", false]],
        });

        const ids = ["t1", "t2", "t3"];

        const noted = QueryKernel.ownChanges(
          queried,
          ids,
          [updated],
          [created],
        );

        assert.deepEqual([...noted.keys()], ["t4"]);
      });

      it("answers a row another alternative makes match for sure", () => {
        const queried = term({
          filter: [{or: [[quantified("none")], [["done", "==", true]]]}],
        });

        const batch = update("t3", {done: true});

        assert.deepEqual(changes(queried, ["t1", "t2"], batch), ["t3"]);
      });

      it("passes over a row of the answer moved out of one alternative that may match by another", () => {
        const queried = term({
          filter: [{or: [[quantified("any")], [["done", "==", false]]]}],
        });

        const batch = update("t1", {done: true});

        assert.deepEqual(changes(queried, ["t1", "t2", "t3"], batch), []);
      });

      it("passes over a row whose nested none can fail by one not held", () => {
        globalThis.Hologram.sync.model[COMMENT].inverses = {
          replies: {
            forward: "parent",
            reference: true,
            sort: [],
            toMany: true,
            type: COMMENT,
          },
        };

        globalThis.Hologram.sync.model[COMMENT].relationships.parent = {
          toMany: false,
          type: COMMENT,
        };

        Model.reset();

        comment("c1", "t3", true);

        const reply = {hidden: true, id: "c2", parent_id: "c1", task_id: null};
        LocalDatabase.putRow(COMMENT, reply);

        const replies = {...quantified("none"), source: ["replies"]};
        const queried = term({filter: [quantified("any", [replies])]});
        const batch = pushed({
          entity_id: "c2",
          entity_type: COMMENT,
          op: "delete",
        });

        assert.deepEqual(changes(queried, ["t1", "t2"], batch), []);
      });

      describe("a path", () => {
        const queried = term({filter: [[["pinned", "hidden"], "!=", false]]});
        const pin = (id, pinnedId) => update(id, {pinned_id: pinnedId});

        beforeEach(() => {
          globalThis.Hologram.sync.model[TASK].relationships = {
            pinned: {toMany: false, type: COMMENT},
          };

          Model.reset();

          comment("c1", "t2", false);
          comment("c2", "t2", true);

          LocalDatabase.putRow(TASK, {
            done: false,
            id: "t3",
            pinned_id: "c1",
            title: "cleo",
          });
        });

        it("passes over a row it leads from to one not held", () => {
          assert.deepEqual(
            changes(queried, ["t1", "t2"], pin("t1", "c9"), pin("t3", "c9")),
            [],
          );
        });

        it("answers a row it leads from to a held one", () => {
          assert.deepEqual(
            changes(queried, ["t1", "t2"], pin("t1", "c1"), pin("t3", "c2")),
            ["t1", "t3"],
          );
        });

        it("answers a row it leads from to one the writes delete", () => {
          const batch = pushed({
            entity_id: "c1",
            entity_type: COMMENT,
            op: "delete",
          });

          assert.deepEqual(changes(queried, ["t1", "t2"], batch), ["t3"]);
        });
      });

      it("passes over a row whose derived count reads rows not held, and answers a created one", () => {
        globalThis.Hologram.sync.model[TASK].derived = {
          hiddenCount: {
            definition: {
              query: {
                ...term(),
                cardinality: "count",
                entity: COMMENT,
                filter: [["hidden", "==", true]],
                source: {chain: ["comments"], outer: 1},
              },
            },
            kind: "scalar",
            type: "integer",
          },
        };

        Model.reset();

        comment("c1", "t3", true);

        const queried = term({filter: [["hiddenCount", "==", 0]]});
        const deleted = pushed({
          entity_id: "c1",
          entity_type: COMMENT,
          op: "delete",
        });
        const created = create("t4", {done: false, title: "dan"});

        assert.deepEqual(changes(queried, ["t1", "t2"], deleted, created), [
          "t4",
        ]);
      });

      describe("a set of its own", () => {
        const queried = term({
          filter: [{...quantified("none"), source: ["pins"]}],
        });

        beforeEach(() => {
          globalThis.Hologram.sync.model[TASK].relationships = {
            pins: {toMany: true, type: COMMENT},
          };

          Model.reset();

          comment("c1", null, true);
          comment("c2", null, false);
        });

        const createPinning = (targetId) => {
          const batch = create("t4", {done: false, title: "dan"});

          batch.append({
            entity_id: "t4",
            entity_type: TASK,
            op: "add_relationship",
            relationship: "pins",
            stamp: 1_756_100_000_123 * 1000,
            target_id: targetId,
          });

          return batch;
        };

        it("passes over a row whose filed set can lack one not held", () => {
          LocalDatabase.replaceFacts(TASK, "pins", "t3", ["c1"]);

          const batch = pushed({
            entity_id: "c1",
            entity_type: COMMENT,
            op: "delete",
          });

          assert.deepEqual(changes(queried, ["t1", "t2"], batch), []);
        });

        it("answers a row the writes create with held ones", () => {
          const batch = createPinning("c2");

          assert.deepEqual(changes(queried, ["t1", "t2", "t3"], batch), ["t4"]);
        });

        it("passes over a row the writes create with one not held", () => {
          const batch = createPinning("c9");

          assert.deepEqual(changes(queried, ["t1", "t2", "t3"], batch), []);
        });
      });

      describe("a derived condition", () => {
        beforeEach(() => {
          globalThis.Hologram.sync.model[TASK].derived = {
            isClear: {
              definition: {
                condition: [quantified("none"), ["done", "==", false]],
              },
              kind: "scalar",
              type: "boolean",
            },
          };

          Model.reset();
        });

        const clear = (value) => term({filter: [["isClear", "==", value]]});

        it("answers a row of the answer a held one settles it for", () => {
          const batch = create("c1", {hidden: true, task_id: "t1"}, COMMENT);

          assert.deepEqual(changes(clear(true), ["t1", "t2", "t3"], batch), [
            "t1",
          ]);
        });

        it("answers a row another clause settles it for", () => {
          const batch = update("t3", {done: true});

          assert.deepEqual(changes(clear(false), ["t1", "t2"], batch), ["t3"]);
        });

        it("passes over a row one not held can change it for", () => {
          comment("c1", "t3", true);
          const batch = pushed({
            entity_id: "c1",
            entity_type: COMMENT,
            op: "delete",
          });

          assert.deepEqual(changes(clear(true), ["t1", "t2"], batch), []);
        });
      });

      describe("a derived set", () => {
        const field = (overrides = {}) => ({
          definition: {
            query: {
              ...term(),
              entity: COMMENT,
              filter: [["hidden", "==", true]],
              sort: [["id", "asc"]],
              source: {chain: ["comments"], outer: 1},
              ...overrides,
            },
          },
          kind: "set",
          type: COMMENT,
        });

        const over = (quantifier) =>
          term({filter: [{filter: [], quantifier, source: ["hiddenOnes"]}]});

        const hide = (taskId) =>
          create("c1", {hidden: true, task_id: taskId}, COMMENT);

        const define = (definition) => {
          globalThis.Hologram.sync.model[TASK].derived = {
            hiddenOnes: definition,
          };

          Model.reset();
        };

        beforeEach(() => {
          define(field());
        });

        it("answers a row whose any a row surely in it satisfies", () => {
          assert.deepEqual(changes(over("any"), ["t1", "t2"], hide("t3")), [
            "t3",
          ]);
        });

        it("answers a row of the answer whose none a row surely in it fails", () => {
          assert.deepEqual(
            changes(over("none"), ["t1", "t2", "t3"], hide("t2")),
            ["t2"],
          );
        });

        it("passes over a row whose none can fail by one not held", () => {
          comment("c1", "t3", true);
          const batch = pushed({
            entity_id: "c1",
            entity_type: COMMENT,
            op: "delete",
          });

          assert.deepEqual(changes(over("none"), ["t1", "t2"], batch), []);
        });

        it("passes over a row whose any a bounded one can push out", () => {
          define(field({take: 1}));

          const queried = term({
            filter: [quantified("any", [["id", "==", "c1"]])],
          });

          queried.filter[0].source = ["hiddenOnes"];

          assert.deepEqual(changes(queried, ["t1", "t2"], hide("t3")), []);
        });

        it("passes over a row whose any a row only possibly in it satisfies", () => {
          globalThis.Hologram.sync.model[COMMENT].inverses = {
            replies: {
              forward: "parent",
              reference: true,
              sort: [],
              toMany: true,
              type: COMMENT,
            },
          };

          globalThis.Hologram.sync.model[COMMENT].relationships.parent = {
            toMany: false,
            type: COMMENT,
          };

          define(field({
            filter: [{...quantified("none"), source: ["replies"]}],
          }));

          comment("c1", "t3", false);

          LocalDatabase.putRow(COMMENT, {
            hidden: true,
            id: "c2",
            parent_id: "c1",
            task_id: null,
          });

          const batch = pushed({
            entity_id: "c2",
            entity_type: COMMENT,
            op: "delete",
          });

          assert.deepEqual(changes(over("any"), ["t1", "t2"], batch), []);
        });
      });

      describe("shown by runIds()", () => {
        const shown = (queried, rootIds, ownIds, batches) =>
          QueryKernel.runIds(queried, rootIds, new Set(ownIds), batches).map(
            ({row}) => row.id,
          );

        const confirm = (batch) => Overlay.promote(batch, {}, {});

        it("takes out a row a later write leaves only possibly matching", () => {
          const queried = term({
            filter: [{or: [[quantified("none")], [["done", "==", true]]]}],
          });

          const first = update("t3", {done: true});
          const ids = ["t1", "t2"];

          assert.deepEqual(shown(queried, ids, ["t3"], [first]), [
            "t1",
            "t2",
            "t3",
          ]);

          const second = updateLater("t3", {done: false});

          assert.deepEqual(shown(queried, ids, ["t3"], [first, second]), ids);
        });

        it("keeps a created row once its write is confirmed", () => {
          const batch = create("t4", {done: false, title: "dan"});
          const ids = ["t1", "t2", "t3"];
          const answer = () => shown(commented("none"), ids, ["t4"], [batch]);

          assert.deepEqual(answer(), [...ids, "t4"]);

          confirm(batch);

          assert.deepEqual(answer(), [...ids, "t4"]);
        });

        it("keeps a row of the answer that was created here and can match by one not held", () => {
          const created = create("t4", {done: false, title: "dan"});
          confirm(created);

          const renamed = updateLater("t4", {title: "abe"});

          assert.deepEqual(
            shown(commented("any"), ["t1", "t4"], ["t4"], [created, renamed]),
            ["t4", "t1"],
          );
        });

        it("keeps a row out once the delete that took it out is confirmed", () => {
          globalThis.Hologram.sync.model[TASK].relationships = {
            pinned: {toMany: false, type: COMMENT},
          };

          Model.reset();

          const queried = term({
            filter: [[["pinned", "hidden"], "==", false]],
          });

          comment("c1", "t2", false);

          LocalDatabase.putRow(TASK, {
            done: false,
            id: "t3",
            pinned_id: "c1",
            title: "cleo",
          });

          const batch = pushed({
            entity_id: "c1",
            entity_type: COMMENT,
            op: "delete",
          });
          const answer = () => shown(queried, ["t3"], ["t3"], [batch]);

          assert.deepEqual(answer(), []);

          confirm(batch);

          assert.deepEqual(answer(), []);
        });

        it("leaves the rows where they are, with no new one, in an order rows not held can change", () => {
          globalThis.Hologram.sync.model[TASK].derived = {
            commentCount: {
              definition: {
                query: {
                  ...term(),
                  cardinality: "count",
                  entity: COMMENT,
                  filter: [],
                  source: {chain: ["comments"], outer: 1},
                },
              },
              kind: "scalar",
              type: "integer",
            },
          };

          Model.reset();

          const queried = term({
            sort: [
              ["commentCount", "asc"],
              ["id", "asc"],
            ],
          });

          const moving = create("c1", {hidden: false, task_id: "t1"}, COMMENT);
          const leaving = update("t2", {done: true});
          const entering = create("t4", {done: false, title: "dan"});

          assert.deepEqual(
            shown(
              queried,
              ["t1", "t2", "t3"],
              ["t1", "t2", "t4"],
              [moving, leaving, entering],
            ),
            ["t1", "t3"],
          );
        });
      });

      it("keeps a row of the answer that may still match where the writes move it", () => {
        const queried = commented("any");
        const batch = update("t1", {title: "zoe"});

        assert.deepEqual(changes(queried, ["t1", "t2"], batch), ["t1"]);

        assert.deepEqual(
          QueryKernel.runIds(queried, ["t1", "t2"], new Set(["t1"])).map(
            ({row}) => row.id,
          ),
          ["t2", "t1"],
        );
      });
    });
  });

  describe("derived fields the server states", () => {
    const NOTE = "MyApp.Note";
    const POST = "MyApp.Post";
    const ROOM = "MyApp.Room";

    let originalDigest, originalSync;

    const term = (overrides = {}) => ({
      cardinality: "set",
      entity: ROOM,
      filter: [["open", "==", true]],
      include: {},
      skip: null,
      sort: [
        ["name", "asc"],
        ["id", "asc"],
      ],
      take: null,
      ...overrides,
    });

    const counted = term({include: {post_count: null}});

    const notesTerm = (overrides = {}) =>
      term({
        entity: NOTE,
        filter: [["open", "==", true]],
        sort: [["id", "asc"]],
        ...overrides,
      });

    const roomsOfNotes = notesTerm({
      include: {room: {...counted, filter: [], sort: []}},
    });

    const stating = (counts) => ({
      [ROOM]: Object.fromEntries(
        Object.entries(counts).map(([id, count]) => [id, {post_count: count}]),
      ),
    });

    const answer = (queried, ids, values, ownIds = [], ownBatches = []) =>
      QueryKernel.runIds(
        queried,
        ids,
        new Set(ownIds),
        ownBatches,
        null,
        ids,
        values,
      );

    const counts = (nodes) => nodes.map((node) => node.includes.post_count);

    const ids = (nodes) => nodes.map((node) => node.row.id);

    const pushed = (write) => {
      const batch = new Batch("rooms");

      batch.append({
        entity_type: ROOM,
        stamp: 1_756_100_000_123 * 1000,
        ...write,
      });
      Overlay.push(batch);

      return batch;
    };

    const create = (id, data, type = ROOM) =>
      pushed({entity_id: id, entity_type: type, new_data: data, op: "create"});

    const update = (id, data, type = ROOM) =>
      pushed({entity_id: id, entity_type: type, new_data: data, op: "update"});

    const changes = (queried, rootIds, values, ...batches) =>
      [
        ...QueryKernel.ownChanges(queried, rootIds, batches, [], values).keys(),
      ].sort();

    beforeEach(() => {
      originalDigest = SyncStream.servedDataModelDigest;
      originalSync = globalThis.Hologram.sync;

      const entity = (attributes, overrides = {}) => ({
        attributes: {id: "id", open: "boolean", ...attributes},
        constraints: {},
        defaults: {},
        derived: {},
        enumValues: {},
        frameworkFields: [],
        inverses: {},
        relationships: {},
        serverOnly: [],
        ...overrides,
      });

      const inverse = (type) => ({
        forward: "room",
        reference: true,
        sort: [],
        toMany: true,
        type,
      });

      globalThis.Hologram.sync = {
        dataModelDigest: "d1",
        lazyTypes: [POST],
        model: {
          [NOTE]: entity(
            {},
            {
              derived: {
                room_post_count: {
                  definition: {name: ["room", "post_count"]},
                  kind: "scalar",
                  type: "integer",
                },
              },
              relationships: {room: {toMany: false, type: ROOM}},
            },
          ),
          [POST]: entity(
            {},
            {relationships: {room: {toMany: false, type: ROOM}}},
          ),
          [ROOM]: entity(
            {name: "string"},
            {
              derived: {
                post_count: {
                  definition: {
                    query: term({
                      cardinality: "count",
                      entity: POST,
                      filter: [],
                      sort: [],
                      source: {chain: ["posts"], owner: ROOM},
                    }),
                  },
                  kind: "scalar",
                  type: "integer",
                },
              },
              inverses: {notes: inverse(NOTE), posts: inverse(POST)},
              relationships: {
                parent: {toMany: false, type: ROOM},
                rooms: {toMany: true, type: ROOM},
              },
            },
          ),
        },
      };

      LocalDatabase.reset();
      Model.reset();
      Overlay.reset();

      LocalDatabase.markAllSynced();

      LocalDatabase.putRow(ROOM, {id: "r1", name: "ada", open: true});
      LocalDatabase.putRow(ROOM, {id: "r2", name: "bob", open: true});
      LocalDatabase.putRow(ROOM, {id: "r3", name: "cleo", open: false});
      LocalDatabase.putRow(POST, {id: "p1", open: true, room_id: "r1"});
      LocalDatabase.putRow(NOTE, {id: "n1", open: true, room_id: "r1"});
      LocalDatabase.putRow(NOTE, {id: "n2", open: false, room_id: "r2"});
    });

    afterEach(() => {
      SyncStream.servedDataModelDigest = originalDigest;
      globalThis.Hologram.sync = originalSync;

      Model.reset();
      Overlay.reset();
    });

    describe("in an answer", () => {
      it("reads the stated value rather than counting the held rows", () => {
        const nodes = answer(counted, ["r1", "r2"], stating({r1: 42, r2: 7}));

        assert.deepEqual(counts(nodes), [42, 7]);
      });

      it("reads a stated null", () => {
        const nodes = answer(counted, ["r1"], stating({r1: null}));

        assert.deepEqual(counts(nodes), [null]);
      });

      it("reads a stated integer past a Number's exact range as a BigInt", () => {
        const nodes = answer(
          counted,
          ["r1"],
          stating({r1: "9007199254740993"}),
        );

        assert.deepEqual(counts(nodes), [9007199254740993n]);
      });

      it("counts the held rows of a row with no stated value", () => {
        const nodes = answer(counted, ["r1", "r2"], stating({r2: 7}));

        assert.deepEqual(counts(nodes), [1, 7]);
      });

      it("counts the held rows when no values are given", () => {
        assert.deepEqual(counts(QueryKernel.runIds(counted, ["r1"])), [1]);
      });

      it("ignores a value given for a field the server doesn't state", () => {
        globalThis.Hologram.sync.lazyTypes = [];

        const nodes = answer(counted, ["r1"], stating({r1: 42}));

        assert.deepEqual(counts(nodes), [1]);
      });

      it("reads a value stated before the tab was served across models", () => {
        SyncStream.servedDataModelDigest = "d2";

        const nodes = answer(counted, ["r1"], stating({r1: 42}));

        assert.deepEqual(counts(nodes), [42]);
      });

      it("reads the stated value of an included row", () => {
        const [node] = answer(roomsOfNotes, ["n1"], stating({r1: 42}));

        assert.equal(node.includes.room.includes.post_count, 42);
      });

      it("reads the stated value a field with no stated one is computed from", () => {
        const [node] = answer(
          notesTerm({include: {room_post_count: null}}),
          ["n1"],
          stating({r1: 42}),
        );

        assert.equal(node.includes.room_post_count, 42);
      });

      it("filters and sorts an included set by the stated values", () => {
        LocalDatabase.putRow(ROOM, {id: "r4", name: "dan", open: true});
        LocalDatabase.replaceFacts(ROOM, "rooms", "r4", ["r1", "r2", "r3"]);

        const queried = term({
          include: {
            rooms: term({
              filter: [["post_count", ">", 1]],
              sort: [
                ["post_count", "desc"],
                ["id", "asc"],
              ],
            }),
          },
        });

        const [node] = answer(queried, ["r4"], stating({r1: 1, r2: 5, r3: 9}));

        assert.deepEqual(ids(node.includes.rooms), ["r3", "r2"]);
      });

      it("reads the stated values of a page's rows, answered or not", () => {
        const nodes = QueryKernel.runIds(
          counted,
          ["r1", "r2"],
          new Set(),
          [],
          {
            isAnswered: (_type, id) => id === "r1",
            isForeignInverse: () => false,
            isLeftOut: () => false,
          },
          ["r1"],
          stating({r1: 42, r2: 7}),
        );

        assert.deepEqual(counts(nodes), [42, 7]);
      });
    });

    describe("with this client's own writes", () => {
      const busy = (overrides = {}) =>
        term({
          filter: [
            ["open", "==", true],
            ["post_count", ">", 1],
          ],
          ...overrides,
        });

      it("leaves out a row whose match reads a stated value", () => {
        const values = stating({r1: 42, r3: 9});
        const batch = update("r3", {open: true});

        assert.deepEqual(changes(busy(), ["r1"], values, batch), []);
      });

      it("keeps a row of the answer whose match reads a stated value", () => {
        const values = stating({r1: 42});
        const batch = create("p2", {open: true, room_id: "r1"}, POST);

        assert.deepEqual(changes(busy(), ["r1"], values, batch), []);
      });

      it("takes out a row of the answer whatever its stated value is", () => {
        const values = stating({r1: 42});
        const batch = update("r1", {open: false});

        assert.deepEqual(changes(busy(), ["r1"], values, batch), ["r1"]);
      });

      it("leaves the rows where they are in an order by stated values", () => {
        const sorted = counted.sort;

        const queried = {...counted, sort: [["post_count", "asc"], ...sorted]};
        const batch = create("r4", {name: "dan", open: true});

        const nodes = answer(
          queried,
          ["r2", "r1"],
          stating({r1: 42, r2: 7}),
          ["r4"],
          [batch],
        );

        assert.deepEqual(ids(nodes), ["r2", "r1"]);
      });

      it("adds an existing row whose included field has a stated value", () => {
        const values = stating({r1: 42, r3: 9});
        const batch = update("r3", {open: true});

        assert.deepEqual(changes(counted, ["r1"], values, batch), ["r3"]);

        const nodes = answer(counted, ["r1"], values, ["r3"], [batch]);

        assert.deepEqual(ids(nodes), ["r1", "r3"]);
        assert.deepEqual(counts(nodes), [42, 9]);
      });

      it("adds an existing row with a field not stated yet computed from the held rows", () => {
        LocalDatabase.putRow(POST, {id: "p3", open: true, room_id: "r3"});

        const values = stating({r1: 42});
        const batch = update("r3", {open: true});

        assert.deepEqual(changes(counted, ["r1"], values, batch), ["r3"]);

        const nodes = answer(counted, ["r1"], values, ["r3"], [batch]);

        assert.deepEqual(ids(nodes), ["r1", "r3"]);
        assert.deepEqual(counts(nodes), [42, 1]);
      });

      it("adds a row this client created, with its field computed from the held rows", () => {
        const values = stating({r1: 42});

        const batches = [
          create("r4", {name: "dan", open: true}),
          create("p2", {open: true, room_id: "r4"}, POST),
        ];

        assert.deepEqual(changes(counted, ["r1"], values, ...batches), ["r4"]);

        const nodes = answer(counted, ["r1"], values, ["r4"], batches);

        assert.deepEqual(ids(nodes), ["r1", "r4"]);
        assert.deepEqual(counts(nodes), [42, 1]);
      });

      describe("over an included row with no stated value", () => {
        const roomCounts = (nodes) =>
          nodes.map((node) => node.includes.room.includes.post_count);

        const values = stating({r1: 42});

        beforeEach(() => {
          LocalDatabase.putRow(POST, {id: "p2", open: true, room_id: "r2"});
        });

        it("adds a row this client created", () => {
          const batch = create("n3", {open: true, room_id: "r2"}, NOTE);

          assert.deepEqual(changes(roomsOfNotes, ["n1"], values, batch), [
            "n3",
          ]);

          const nodes = answer(roomsOfNotes, ["n1"], values, ["n3"], [batch]);

          assert.deepEqual(ids(nodes), ["n1", "n3"]);
          assert.deepEqual(roomCounts(nodes), [42, 1]);
        });

        it("keeps a listed row pointed at it", () => {
          const batch = update("n1", {room_id: "r2"}, NOTE);

          assert.deepEqual(changes(roomsOfNotes, ["n1"], values, batch), []);

          const nodes = answer(roomsOfNotes, ["n1"], values, [], [batch]);

          assert.deepEqual(ids(nodes), ["n1"]);
          assert.deepEqual(roomCounts(nodes), [1]);
        });

        it("adds an existing row", () => {
          const batch = update("n2", {open: true}, NOTE);

          assert.deepEqual(changes(roomsOfNotes, ["n1"], values, batch), [
            "n2",
          ]);

          const nodes = answer(roomsOfNotes, ["n1"], values, ["n2"], [batch]);

          assert.deepEqual(ids(nodes), ["n1", "n2"]);
          assert.deepEqual(roomCounts(nodes), [42, 1]);
        });
      });

      it("leaves out a row whose match reads the stated value of a row this client created", () => {
        const queried = notesTerm({
          filter: [
            ["open", "==", true],
            [["room", "post_count"], "<", 1],
          ],
        });

        const values = stating({r4: 5});

        const batches = [
          create("r4", {name: "dan", open: true}),
          update("n2", {open: true, room_id: "r4"}, NOTE),
        ];

        assert.deepEqual(changes(queried, [], values, ...batches), []);
        assert.deepEqual(answer(queried, [], values, ["n2"], batches), []);
      });

      it("reads only the rows a derived field surely holds when a stated value filters them", () => {
        globalThis.Hologram.sync.model[ROOM].derived.shown_rooms = {
          definition: {
            query: term({
              filter: [
                {or: [[["post_count", ">", 1]], [["name", "==", "ada"]]]},
              ],
              source: {chain: ["rooms"], owner: ROOM},
            }),
          },
          entity: ROOM,
          kind: "set",
        };

        Model.reset();

        LocalDatabase.markTypesSynced([ROOM]);
        LocalDatabase.replaceFacts(ROOM, "rooms", "r3", ["r1", "r2"]);

        const showing = (name) =>
          term({
            filter: [
              ["open", "==", true],
              {
                filter: [["name", "==", name]],
                quantifier: "any",
                source: ["shown_rooms"],
              },
            ],
          });

        const values = stating({r1: 0, r2: 7});
        const batch = update("r3", {open: true});

        assert.deepEqual(changes(showing("ada"), [], values, batch), ["r3"]);
        assert.deepEqual(changes(showing("bob"), [], values, batch), []);
      });

      describe("over a count of rows filtered by a stated value", () => {
        const busy = ["post_count", ">", 1];
        const closed = ["open", "==", false];

        // A room matches when it counts no related room matching the filter.
        const countingNone = (filter) => {
          globalThis.Hologram.sync.model[ROOM].derived.room_count = {
            definition: {
              query: term({
                cardinality: "count",
                filter,
                sort: [],
                source: {chain: ["rooms"], owner: ROOM},
              }),
            },
            kind: "scalar",
            type: "integer",
          };

          Model.reset();

          return term({
            filter: [
              ["open", "==", true],
              ["room_count", "==", 0],
            ],
          });
        };

        beforeEach(() => {
          LocalDatabase.markTypesSynced([ROOM]);
          LocalDatabase.replaceFacts(ROOM, "rooms", "r3", ["r2"]);
        });

        for (const [order, filter] of [
          ["the value first", [busy, closed]],
          ["the value last", [closed, busy]],
        ]) {
          it(`adds a row whose count another condition settles, ${order}`, () => {
            const batch = update("r3", {open: true});

            assert.deepEqual(
              changes(countingNone(filter), ["r1"], stating({r2: 7}), batch),
              ["r3"],
            );
          });
        }

        it("adds a row whose count a condition on the row itself settles", () => {
          const named = ["name", "==", {attribute: {name: "name", outer: 1}}];

          const batch = update("r3", {open: true});

          assert.deepEqual(
            changes(
              countingNone([busy, named]),
              ["r1"],
              stating({r2: 7}),
              batch,
            ),
            ["r3"],
          );
        });

        for (const [order, filter] of [
          ["the value first", [busy, ["open", "==", true]]],
          ["the value last", [["open", "==", true], busy]],
        ]) {
          it(`leaves out a row whose count the value decides, ${order}`, () => {
            const batch = update("r3", {open: true});

            assert.deepEqual(
              changes(countingNone(filter), ["r1"], stating({r2: 0}), batch),
              [],
            );
          });
        }
      });
    });
  });

  // Mirrors the interpreter's "run/3 - inverse includes" describe case for case, then the cases only
  // a client has: writes it has not sent yet, folded into what an inverse reads.
  describe("run() - inverse includes", () => {
    const CHANNEL = "MyApp.Channel";
    const LABEL = "MyApp.Label";
    const MESSAGE = "MyApp.Message";
    const TOPIC = "MyApp.Topic";

    const node = (entity, include = {}, overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity,
          filter: [],
          include,
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    // The term as normalization leaves it: the declared order, then the id.
    const messagesTerm = (overrides = {}) =>
      node(
        MESSAGE,
        {},
        Object.assign(
          {
            sort: [
              ["position", "asc"],
              ["id", "asc"],
            ],
          },
          overrides,
        ),
      );

    const bodies = (nodes) => nodes.map((each) => each.row.body);

    const byName = (nodes, read) =>
      Object.fromEntries(nodes.map((each) => [each.row.name, read(each)]));

    const pushed = (...writes) => {
      const batch = new Batch("messages");

      for (const write of writes) {
        batch.append(write);
      }

      Overlay.push(batch);

      return batch;
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [CHANNEL]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            inverses: {
              messages: {
                forward: "channel",
                reference: true,
                sort: [["position", "asc"]],
                toMany: true,
                type: MESSAGE,
              },
              topic: {
                forward: "channel",
                reference: true,
                sort: [],
                toMany: false,
                type: TOPIC,
              },
            },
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
                type: MESSAGE,
              },
            },
            relationships: {},
            serverOnly: [],
          },
          [MESSAGE]: {
            attributes: {body: "string", id: "id", position: "integer"},
            enumValues: {},
            relationships: {
              channel: {optional: true, toMany: false, type: CHANNEL},
              labels: {toMany: true, type: LABEL},
            },
            serverOnly: [],
          },
          [TOPIC]: {
            attributes: {id: "id", summary: "string"},
            enumValues: {},
            relationships: {
              channel: {optional: true, toMany: false, type: CHANNEL},
            },
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();
      Overlay.reset();

      LocalDatabase.putRow(CHANNEL, {id: "c1", name: "general"});
      LocalDatabase.putRow(CHANNEL, {id: "c2", name: "random"});
    });

    afterEach(() => {
      Overlay.reset();
    });

    const message = (id, channelId, body, position) =>
      LocalDatabase.putRow(MESSAGE, {
        body,
        channel_id: channelId,
        id,
        position,
      });

    it("fills an inverse set with the related rows naming the row, in the declared order", () => {
      message("m1", "c1", "second", 2);
      message("m2", "c1", "first", 1);
      message("m3", "c2", "elsewhere", 1);

      const nodes = QueryKernel.run(node(CHANNEL, {messages: messagesTerm()}));

      assert.deepEqual(
        byName(nodes, (each) => bodies(each.includes.messages)),
        {general: ["first", "second"], random: ["elsewhere"]},
      );
    });

    it("breaks a tie in the declared order by id", () => {
      message("m2", "c1", "b", 1);
      message("m1", "c1", "a", 1);

      const [general] = QueryKernel.run(
        node(CHANNEL, {messages: messagesTerm()}),
      );

      assert.deepEqual(
        general.includes.messages.map((each) => each.row.id),
        ["m1", "m2"],
      );
    });

    it("puts an inverse set through the include's own clauses", () => {
      message("m1", "c1", "one", 1);
      message("m2", "c1", "two", 2);
      message("m3", "c1", "three", 3);

      const include = {
        messages: messagesTerm({
          filter: [["position", ">", 1]],
          sort: [
            ["position", "desc"],
            ["id", "asc"],
          ],
          take: 1,
        }),
      };

      const [general] = QueryKernel.run(node(CHANNEL, include));

      assert.deepEqual(bodies(general.includes.messages), ["three"]);
    });

    it("leaves a related row whose reference is nil out of every inverse", () => {
      message("m1", "c1", "kept", 1);
      message("m2", null, "orphan", 1);

      const nodes = QueryKernel.run(node(CHANNEL, {messages: messagesTerm()}));

      assert.deepEqual(
        byName(nodes, (each) => bodies(each.includes.messages)),
        {general: ["kept"], random: []},
      );
    });

    it("fills an inverse of a to-many with the related rows its ids name", () => {
      LocalDatabase.putRow(LABEL, {id: "l1", name: "urgent"});
      LocalDatabase.putRow(LABEL, {id: "l2", name: "later"});
      message("m1", null, "tagged", 1);
      message("m2", null, "both", 2);
      message("m3", null, "untagged", 3);
      LocalDatabase.replaceFacts(LABEL, "messages", "l1", ["m1", "m2"]);
      LocalDatabase.replaceFacts(LABEL, "messages", "l2", ["m2"]);

      const nodes = QueryKernel.run(node(LABEL, {messages: node(MESSAGE)}, {}));

      assert.deepEqual(
        byName(nodes, (each) => bodies(each.includes.messages).sort()),
        {later: ["both"], urgent: ["both", "tagged"]},
      );
    });

    it("fills a single inverse with the row naming it, or nil", () => {
      LocalDatabase.putRow(TOPIC, {
        channel_id: "c1",
        id: "t1",
        summary: "welcome",
      });

      const nodes = QueryKernel.run(
        node(CHANNEL, {topic: node(TOPIC, {}, {sort: []})}),
      );

      assert.deepEqual(
        byName(nodes, (each) => each.includes.topic?.row.summary ?? null),
        {general: "welcome", random: null},
      );
    });

    it("nests an include under an inverse set", () => {
      LocalDatabase.putRow(LABEL, {id: "l1", name: "urgent"});
      message("m1", "c1", "tagged", 1);
      LocalDatabase.replaceFacts(MESSAGE, "labels", "m1", ["l1"]);

      const include = {
        messages: messagesTerm({include: {labels: node(LABEL)}}),
      };

      const [general] = QueryKernel.run(node(CHANNEL, include));
      const [included] = general.includes.messages;

      assert.deepEqual(
        included.includes.labels.map((each) => each.row.name),
        ["urgent"],
      );
    });

    it("reads an inverse below the root, matched to the row including it", () => {
      LocalDatabase.putRow(TOPIC, {
        channel_id: "c1",
        id: "t1",
        summary: "welcome",
      });
      message("m1", "c1", "in general", 1);
      message("m2", "c2", "in random", 1);

      const include = {
        channel: node(
          CHANNEL,
          {messages: messagesTerm(), topic: node(TOPIC, {}, {sort: []})},
          {sort: []},
        ),
      };

      const nodes = QueryKernel.run(
        node(MESSAGE, include, {filter: [["body", "==", "in general"]]}),
      );

      assert.equal(nodes.length, 1);
      assert.equal(
        nodes[0].includes.channel.includes.topic.row.summary,
        "welcome",
      );

      assert.deepEqual(bodies(nodes[0].includes.channel.includes.messages), [
        "in general",
      ]);
    });

    // A row the session may not read never reaches the client, and an id naming a row it does
    // not hold is passed over - the browser's side of the server's read rules.
    it("passes over an id naming a row the client does not hold", () => {
      LocalDatabase.putRow(LABEL, {id: "l1", name: "urgent"});
      message("m1", null, "shown", 1);
      LocalDatabase.replaceFacts(LABEL, "messages", "l1", ["m1", "m_hidden"]);

      const [urgent] = QueryKernel.run(node(LABEL, {messages: node(MESSAGE)}));

      assert.deepEqual(bodies(urgent.includes.messages), ["shown"]);
    });

    it("reads a pending move of a related row under the row it moved to", () => {
      message("m1", "c1", "moving", 1);

      pushed({
        entity_id: "m1",
        entity_type: MESSAGE,
        new_data: {channel_id: "c2"},
        op: "update",
        stamp: 1_756_100_000_123 * 1000,
      });

      const nodes = QueryKernel.run(node(CHANNEL, {messages: messagesTerm()}));

      assert.deepEqual(
        byName(nodes, (each) => bodies(each.includes.messages)),
        {general: [], random: ["moving"]},
      );
    });

    it("reads a pending edge of a related row through an inverse of a to-many", () => {
      LocalDatabase.putRow(LABEL, {id: "l1", name: "urgent"});
      message("m1", null, "added", 1);
      message("m2", null, "removed", 2);
      LocalDatabase.replaceFacts(LABEL, "messages", "l1", ["m2"]);

      pushed(
        {
          entity_id: "m1",
          entity_type: MESSAGE,
          op: "add_relationship",
          relationship: "labels",
          stamp: 1_756_100_000_123_000,
          target_id: "l1",
        },
        {
          entity_id: "m2",
          entity_type: MESSAGE,
          op: "delete_relationship",
          relationship: "labels",
          stamp: 1_756_100_000_123_000,
          target_id: "l1",
        },
      );

      const [urgent] = QueryKernel.run(node(LABEL, {messages: node(MESSAGE)}));

      assert.deepEqual(bodies(urgent.includes.messages), ["added"]);
    });

    it("drops a related row a pending delete takes away from an inverse of a to-many", () => {
      LocalDatabase.putRow(LABEL, {id: "l1", name: "urgent"});
      message("m1", null, "deleted", 1);
      message("m2", null, "kept", 2);
      LocalDatabase.replaceFacts(LABEL, "messages", "l1", ["m1", "m2"]);

      pushed({entity_id: "m1", entity_type: MESSAGE, op: "delete"});

      const [urgent] = QueryKernel.run(node(LABEL, {messages: node(MESSAGE)}));

      assert.deepEqual(bodies(urgent.includes.messages), ["kept"]);
    });

    it("drops a related row a pending delete takes away", () => {
      message("m1", "c1", "deleted", 1);

      pushed({entity_id: "m1", entity_type: MESSAGE, op: "delete"});

      const [general] = QueryKernel.run(
        node(CHANNEL, {messages: messagesTerm()}),
      );

      assert.deepEqual(general.includes.messages, []);
    });
  });

  // Mirrors the interpreter's "run/3 - self-referencing inverses" describe, then the case only a
  // client has: a write it has not sent yet, folded into the side of the edge it names.
  describe("run() - self-referencing inverses", () => {
    const POST = "MyApp.Post";

    const node = (include = {}, sort = [["id", "asc"]]) => ({
      cardinality: "set",
      entity: POST,
      filter: [],
      include,
      skip: null,
      sort,
      take: null,
    });

    const byBody = (nodes, name) =>
      Object.fromEntries(
        nodes.map((each) => [
          each.row.body,
          each.includes[name].map((included) => included.row.body),
        ]),
      );

    const post = (id, body, parentId = null) =>
      LocalDatabase.putRow(POST, {body, id, parent_id: parentId});

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [POST]: {
            attributes: {body: "string", id: "id"},
            enumValues: {},
            inverses: {
              followers: {
                forward: "follows",
                reference: false,
                sort: [],
                toMany: true,
                type: POST,
              },
              replies: {
                forward: "parent",
                reference: true,
                sort: [["body", "asc"]],
                toMany: true,
                type: POST,
              },
            },
            relationships: {
              follows: {toMany: true, type: POST},
              parent: {optional: true, toMany: false, type: POST},
            },
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();
      Overlay.reset();
    });

    afterEach(() => {
      Overlay.reset();
    });

    it("fills an inverse of a to-one of the type's own with the rows naming the row", () => {
      post("p1", "parent");
      post("p2", "second reply", "p1");
      post("p3", "first reply", "p1");

      const replies = node({}, [
        ["body", "asc"],
        ["id", "asc"],
      ]);

      const nodes = QueryKernel.run(node({replies}));

      assert.deepEqual(byBody(nodes, "replies"), {
        "first reply": [],
        parent: ["first reply", "second reply"],
        "second reply": [],
      });
    });

    it("fills an inverse of a to-many of the type's own with the rows its ids name", () => {
      post("p1", "followed");
      post("p2", "fan");
      post("p3", "other fan");
      LocalDatabase.replaceFacts(POST, "followers", "p1", ["p2", "p3"]);
      LocalDatabase.replaceFacts(POST, "followers", "p2", ["p1"]);
      LocalDatabase.replaceFacts(POST, "followers", "p3", []);

      const nodes = QueryKernel.run(node({followers: node()}));

      assert.deepEqual(byBody(nodes, "followers"), {
        fan: ["followed"],
        followed: ["fan", "other fan"],
        "other fan": [],
      });
    });

    // The write names the fan's follows, so only the followed row gains a follower from it.
    it("folds a pending edge of the type's own to-many into the side it names", () => {
      post("p1", "followed");
      post("p2", "fan");
      LocalDatabase.replaceFacts(POST, "follows", "p1", []);
      LocalDatabase.replaceFacts(POST, "follows", "p2", []);
      LocalDatabase.replaceFacts(POST, "followers", "p1", []);
      LocalDatabase.replaceFacts(POST, "followers", "p2", []);

      const batch = new Batch("posts");

      batch.append({
        entity_id: "p2",
        entity_type: POST,
        op: "add_relationship",
        relationship: "follows",
        stamp: 1_756_100_000_123_000,
        target_id: "p1",
      });

      Overlay.push(batch);

      const nodes = QueryKernel.run(node({followers: node(), follows: node()}));

      assert.deepEqual(byBody(nodes, "followers"), {
        fan: [],
        followed: ["fan"],
      });

      assert.deepEqual(byBody(nodes, "follows"), {
        fan: ["followed"],
        followed: [],
      });
    });
  });

  // Mirrors the derived-field describes of the interpreter suite, case for case, over the model the
  // build bakes for the same fixtures (see support/fixtures/derived_model.mjs).
  describe("run() - derived fields", () => {
    const CHANNEL = "MyApp.Channel";
    const MEMBER = "MyApp.Member";
    const PLAYER = "MyApp.Player";

    const term = (entity, overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const nicknames = (filter) =>
      QueryKernel.run(term(MEMBER, {filter}))
        .map((node) => node.row.nickname)
        .sort();

    const scores = (filter) =>
      QueryKernel.run(term(PLAYER, {filter}))
        .map((node) => node.row.score)
        .sort((left, right) => left - right);

    beforeEach(() => {
      globalThis.Hologram.sync = {model: derivedModel};

      LocalDatabase.reset();
      Model.reset();

      LocalDatabase.putRow(CHANNEL, {id: "c1", name: "general"});

      for (const [id, channelId, nickname, score] of [
        ["m1", "c1", "ann", 1],
        ["m2", null, "bob", 5],
        ["m3", "c1", "general", 0],
      ]) {
        LocalDatabase.putRow(MEMBER, {
          channel_id: channelId,
          id,
          nickname,
          score,
        });
      }

      for (const [id, kind, memberId, score] of [
        ["p1", "guest", null, 1],
        ["p2", "guest", "m1", 7],
        ["p3", "staff", "m2", 12],
      ]) {
        LocalDatabase.putRow(PLAYER, {id, kind, member_id: memberId, score});
      }

      LocalDatabase.addFact(PLAYER, "mentors", "p1", "m2");
      LocalDatabase.addFact(PLAYER, "mentors", "p2", "m1");
      LocalDatabase.addFact(PLAYER, "mentors", "p2", "m2");
    });

    it("computes a literal, an attribute and an enum attribute's label", () => {
      assert.deepEqual(nicknames([["top_score", "==", 10]]), [
        "ann",
        "bob",
        "general",
      ]);

      assert.deepEqual(scores([["ratio", ">", 6.5]]), [7, 12]);
      assert.deepEqual(scores([["kind_label", "==", "staff"]]), [12]);
    });

    it("joins strings, missing when an operand is", () => {
      assert.deepEqual(nicknames([["display_name", "!=", "ann (general)"]]), [
        "bob",
        "general",
      ]);

      assert.deepEqual(nicknames([["display_name", "==", null]]), ["bob"]);
    });

    it("takes an if's else branch when its condition does not hold", () => {
      assert.deepEqual(nicknames([["badge", "==", null]]), ["ann", "general"]);
      assert.deepEqual(nicknames([["badge", "==", "top"]]), ["bob"]);
    });

    it("answers a condition field false where its condition does not hold", () => {
      assert.deepEqual(nicknames([["active", "==", true]]), ["ann"]);

      assert.deepEqual(nicknames([["named_after_channel", "==", false]]), [
        "ann",
        "bob",
      ]);
    });

    it("places a missing derived value at the end ascending and descending", () => {
      const sorted = (direction) =>
        QueryKernel.run(
          term(MEMBER, {
            sort: [
              ["channel_load", direction],
              ["id", "asc"],
            ],
          }),
        ).map((node) => node.row.nickname);

      assert.equal(sorted("asc").at(-1), "bob");
      assert.equal(sorted("desc").at(-1), "bob");
    });

    it("reads a count through a missing to-one of a path as missing, not 0", () => {
      assert.deepEqual(nicknames([["channel_load", "==", 0]]), [
        "ann",
        "general",
      ]);

      assert.deepEqual(nicknames([["channel_load", "!=", 4]]), [
        "ann",
        "bob",
        "general",
      ]);
    });

    it("computes a derived field another definition reads", () => {
      assert.deepEqual(scores([["gold", "==", true]]), [12]);
    });

    it("computes a derived field a path ends at on the row the path reaches", () => {
      assert.deepEqual(
        scores([[["member", "display_name"], "==", "ann (general)"]]),
        [7],
      );
    });

    it("compares and sorts a derived enum by its declared order", () => {
      const sortedScores = QueryKernel.run(
        term(PLAYER, {
          sort: [
            ["tier", "asc"],
            ["id", "asc"],
          ],
        }),
      ).map((node) => node.row.score);

      assert.deepEqual(scores([["tier", "<", "bronze"]]), [7, 12]);
      assert.deepEqual(sortedScores, [12, 7, 1]);
    });

    it("keeps null's meaning in a membership on a derived value", () => {
      assert.deepEqual(nicknames([["badge", "in", ["top", null]]]), [
        "ann",
        "bob",
        "general",
      ]);

      assert.deepEqual(nicknames([["badge", "not_in", ["top", null]]]), []);
    });

    it("widens a big integer a float field reads", () => {
      LocalDatabase.putRow(PLAYER, {
        id: "p4",
        kind: "guest",
        member_id: null,
        score: 9007199254740993n,
      });

      const matched = QueryKernel.run(
        term(PLAYER, {filter: [["ratio", "==", 9007199254740992n]]}),
      );

      assert.deepEqual(
        matched.map((node) => node.row.id),
        ["p4"],
      );
    });

    it("compares a derived value with an attribute of the row", () => {
      assert.deepEqual(scores([["ratio", ">", {attribute: "score"}]]), []);

      assert.deepEqual(
        scores([["kind_label", "<=", {attribute: "kind"}]]),
        [1, 7, 12],
      );

      assert.deepEqual(
        scores([["kind", "==", {attribute: "kind_label"}]]),
        [1, 7, 12],
      );
    });

    it("computes derived fields inside a quantifier's condition", () => {
      const quantified = (filter) => [
        {filter, quantifier: "any", source: ["mentors"]},
      ];

      assert.deepEqual(scores(quantified([["active", "==", true]])), [7]);

      assert.deepEqual(
        scores(
          quantified([["score", ">", {attribute: {name: "ratio", outer: 1}}]]),
        ),
        [1],
      );
    });

    it("sorts a to-many include by a derived field", () => {
      const mentors = term(MEMBER, {
        sort: [
          ["active", "asc"],
          ["id", "asc"],
        ],
      });

      const [silver] = QueryKernel.run(
        term(PLAYER, {
          filter: [["score", "==", 7]],
          include: {mentors},
        }),
      );

      assert.deepEqual(
        silver.includes.mentors.map((node) => node.row.nickname),
        ["bob", "ann"],
      );
    });
  });

  describe("run() - derived counts and sets", () => {
    const CHANNEL = "MyApp.Channel";
    const MEMBER = "MyApp.Member";
    const MESSAGE = "MyApp.Message";
    const NOTE = "MyApp.Note";
    const POST = "MyApp.Post";
    const ROOM = "MyApp.Room";
    const TAG = "MyApp.Tag";
    const TEAM = "MyApp.Team";

    let nextId = 0;

    const id = (prefix) => `${prefix}${++nextId}`;

    const term = (entity, overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const names = (entity, filter) =>
      QueryKernel.run(term(entity, {filter}))
        .map((node) => node.row.name)
        .sort();

    const channel = (name, positions) => {
      const channelId = id("c");

      LocalDatabase.putRow(CHANNEL, {id: channelId, name});

      for (const position of positions) {
        LocalDatabase.putRow(MESSAGE, {
          body: "message",
          channel_id: channelId,
          id: id("m"),
          position,
        });
      }

      return channelId;
    };

    const room = (name, postCount) => {
      const roomId = id("r");

      LocalDatabase.putRow(ROOM, {id: roomId, last_read_at: null, name});

      for (let index = 0; index < postCount; index++) {
        LocalDatabase.putRow(POST, {
          author_id: null,
          channel_id: roomId,
          id: id("p"),
          pinned: false,
        });
      }

      return roomId;
    };

    const team = (name, notePublicity) => {
      const teamId = id("t");

      LocalDatabase.putRow(TEAM, {id: teamId, name});

      const noteIds = notePublicity.map((isPublic) => {
        const noteId = id("n");

        LocalDatabase.putRow(NOTE, {
          id: noteId,
          public: isPublic,
          team_id: teamId,
        });

        return noteId;
      });

      return {noteIds, teamId};
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {model: derivedModel};

      LocalDatabase.reset();
      Model.reset();
    });

    it("filters and sorts by a count", () => {
      channel("busy", [1, 2, 3]);
      channel("quiet", [1]);
      channel("empty", []);

      const result = QueryKernel.run(
        term(CHANNEL, {
          filter: [["message_count", ">", 0]],
          sort: [
            ["message_count", "desc"],
            ["id", "asc"],
          ],
        }),
      );

      assert.deepEqual(
        result.map((node) => node.row.name),
        ["busy", "quiet"],
      );
    });

    it("counts the rows a clause reading the owner row matches, none through a missing to-one", () => {
      channel("general", [1, 2, 3]);

      LocalDatabase.putRow(MESSAGE, {
        body: "orphan",
        channel_id: null,
        id: id("m"),
        position: 5,
      });

      const laterPositions = (count) =>
        QueryKernel.run(term(MESSAGE, {filter: [["later_count", "==", count]]}))
          .map((node) => node.row.position)
          .sort((left, right) => left - right);

      assert.deepEqual(laterPositions(1), [2]);
      assert.deepEqual(laterPositions(0), [3, 5]);
    });

    it("counts a row several paths reach once", () => {
      const general = channel("general", [1, 2]);
      const {teamId} = team("team", []);

      for (const nickname of ["ann", "gina"]) {
        const memberId = id("m");

        LocalDatabase.putRow(MEMBER, {
          channel_id: general,
          id: memberId,
          nickname,
          score: 1,
        });

        LocalDatabase.addFact(TEAM, "mentors", teamId, memberId);
      }

      assert.deepEqual(names(TEAM, [["mentor_message_count", "==", 2]]), [
        "team",
      ]);
    });

    it("caps a count by its bounds", () => {
      team("full", [true, true, true]);
      team("sparse", [true]);

      assert.deepEqual(names(TEAM, [["capped_note_count", "==", 2]]), ["full"]);
    });

    it("reads a derived set's bounded rows in a quantifier", () => {
      channel("short", [1, 2]);
      const long = channel("long", [1, 2, 3]);

      const channelIds = QueryKernel.run(
        term(MESSAGE, {
          filter: [
            {
              filter: [["position", "==", 3]],
              quantifier: "any",
              source: ["channel", "recent_messages"],
            },
          ],
        }),
      ).map((node) => node.row.channel_id);

      assert.deepEqual(
        names(CHANNEL, [
          {
            filter: [["position", "==", 1]],
            quantifier: "any",
            source: ["recent_messages"],
          },
        ]),
        ["short"],
      );

      assert.deepEqual(channelIds, [long, long, long]);
    });

    it("counts the rows of a derived set the branch of an if chooses", () => {
      room("general", 3);
      room("random", 2);

      assert.deepEqual(names(ROOM, [["picked_count", "==", 1]]), ["general"]);
      assert.deepEqual(names(ROOM, [["picked_count", "==", 2]]), ["random"]);
    });

    it("reads a derived set at the end of a source through a set", () => {
      room("general", 2);
      room("empty", 0);

      assert.deepEqual(
        names(ROOM, [
          {
            filter: [],
            quantifier: "none",
            source: ["messages", "channel", "recent_messages"],
          },
        ]),
        ["empty"],
      );
    });

    it("holds no rows for a null definition", () => {
      room("general", 1);

      assert.deepEqual(
        names(ROOM, [{filter: [], quantifier: "any", source: ["nothing"]}]),
        [],
      );

      assert.deepEqual(
        names(ROOM, [
          {
            filter: [["pinned", "==", true]],
            quantifier: "all",
            source: ["nothing"],
          },
        ]),
        ["general"],
      );

      assert.deepEqual(
        names(ROOM, [{filter: [], quantifier: "none", source: ["nothing"]}]),
        ["general"],
      );
    });

    it("answers all and none over a derived set's bounded rows", () => {
      channel("short", [1, 2]);
      channel("long", [1, 2, 3]);

      assert.deepEqual(
        names(CHANNEL, [
          {
            filter: [["position", ">", 1]],
            quantifier: "all",
            source: ["recent_messages"],
          },
        ]),
        ["long"],
      );

      assert.deepEqual(
        names(CHANNEL, [
          {
            filter: [["position", "==", 1]],
            quantifier: "none",
            source: ["recent_messages"],
          },
        ]),
        ["long"],
      );
    });

    it("reads no rows through a missing to-one inside a flattened source", () => {
      const general = channel("general", [1, 2]);
      const {teamId} = team("team", []);

      for (const channelId of [general, null]) {
        const memberId = id("m");

        LocalDatabase.putRow(MEMBER, {
          channel_id: channelId,
          id: memberId,
          nickname: "mentor",
          score: 1,
        });

        LocalDatabase.addFact(TEAM, "mentors", teamId, memberId);
      }

      assert.deepEqual(names(TEAM, [["mentor_message_count", "==", 2]]), [
        "team",
      ]);
    });

    it("reads the owner row from a quantifier inside a definition", () => {
      const {noteIds} = team("red", [true, true]);
      team("blue", [true]);

      for (const [noteId, tagName] of [
        [noteIds[0], "red"],
        [noteIds[1], "blue"],
      ]) {
        const tagId = id("g");

        LocalDatabase.putRow(TAG, {a: false, b: null, c: tagName, id: tagId});
        LocalDatabase.addFact(NOTE, "tags", noteId, tagId);
      }

      assert.deepEqual(names(TEAM, [["named_tag_count", "==", 1]]), ["red"]);
    });

    // The client holds only the rows its session may read, so a row it does not hold is neither
    // counted nor a link a count's source passes through.
    it("leaves a row the client does not hold out of a count", () => {
      const {noteIds} = team("team", [true, false]);

      for (const noteId of noteIds) {
        const tagId = id("g");

        LocalDatabase.putRow(TAG, {a: false, b: null, c: "tag", id: tagId});
        LocalDatabase.addFact(NOTE, "tags", noteId, tagId);
      }

      LocalDatabase.deleteRow(NOTE, noteIds[1]);

      assert.deepEqual(names(TEAM, [["note_count", "==", 1]]), ["team"]);
      assert.deepEqual(names(TEAM, [["note_tag_count", "==", 1]]), ["team"]);
    });

    // A fill arrives in pieces, so a pair can name a row the client does not hold yet - it leads
    // nowhere, inside a chain as anywhere.
    it("passes over a pair naming a row the client does not hold inside a chain", () => {
      const general = channel("general", [1, 2]);
      const {teamId} = team("team", []);
      const memberId = id("m");

      LocalDatabase.putRow(MEMBER, {
        channel_id: general,
        id: memberId,
        nickname: "mentor",
        score: 1,
      });

      LocalDatabase.addFact(TEAM, "mentors", teamId, memberId);
      LocalDatabase.addFact(TEAM, "mentors", teamId, "not-held");

      assert.deepEqual(names(TEAM, [["mentor_message_count", "==", 2]]), [
        "team",
      ]);
    });
  });

  describe("run() - derived includes", () => {
    const AUTHOR = "MyApp.Author";
    const CHANNEL = "MyApp.Channel";
    const MESSAGE = "MyApp.Message";
    const NOTE = "MyApp.Note";
    const PLAYER = "MyApp.Player";
    const POST = "MyApp.Post";
    const ROOM = "MyApp.Room";
    const TEAM = "MyApp.Team";

    let nextId;

    const id = (prefix) => `${prefix}${++nextId}`;

    const term = (entity, overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const byName = (nodes) =>
      Object.fromEntries(nodes.map((node) => [node.row.name, node]));

    const channel = (name, positions) => {
      const channelId = id("c");

      LocalDatabase.putRow(CHANNEL, {id: channelId, name});

      for (const position of positions) {
        LocalDatabase.putRow(MESSAGE, {
          body: "message",
          channel_id: channelId,
          id: id("m"),
          position,
        });
      }

      return channelId;
    };

    const post = (roomId, authorId = null) =>
      LocalDatabase.putRow(POST, {
        author_id: authorId,
        channel_id: roomId,
        created_at: null,
        id: id("p"),
        pinned: false,
      });

    const room = (name, postCount = 0) => {
      const roomId = id("r");

      LocalDatabase.putRow(ROOM, {id: roomId, last_read_at: null, name});

      for (let index = 0; index < postCount; index++) {
        post(roomId);
      }

      return roomId;
    };

    const team = (name, notePublicity) => {
      const teamId = id("t");

      LocalDatabase.putRow(TEAM, {id: teamId, name});

      const noteIds = notePublicity.map((isPublic) => {
        const noteId = id("n");

        LocalDatabase.putRow(NOTE, {
          id: noteId,
          public: isPublic,
          team_id: teamId,
        });

        return noteId;
      });

      return {noteIds, teamId};
    };

    beforeEach(() => {
      globalThis.Hologram.sync = {model: derivedModel};

      LocalDatabase.reset();
      Model.reset();

      nextId = 0;
    });

    it("includes a derived value read by its declared type", () => {
      channel("general", [1, 2, 3]);

      LocalDatabase.putRow(PLAYER, {
        id: id("p"),
        kind: "guest",
        member_id: null,
        score: 7,
      });

      const [general] = QueryKernel.run(
        term(CHANNEL, {include: {message_count: null}}),
      );

      const [player] = QueryKernel.run(
        term(PLAYER, {include: {ratio: null, tier: null}}),
      );

      assert.equal(general.includes.message_count, 3);
      assert.deepEqual(player.includes, {ratio: 7, tier: "silver"});
    });

    it("includes a derived set's rows in its order, its bounds applied", () => {
      channel("general", [1, 2, 3]);

      const [general] = QueryKernel.run(
        term(CHANNEL, {include: {recent_messages: term(MESSAGE)}}),
      );

      assert.deepEqual(
        general.includes.recent_messages.map((node) => node.row.position),
        [3, 2],
      );
    });

    it("includes a derived row, or null where there is none", () => {
      channel("busy", [2, 1]);
      channel("empty", []);

      const channels = byName(
        QueryKernel.run(
          term(CHANNEL, {include: {first_message: term(MESSAGE)}}),
        ),
      );

      assert.equal(channels.busy.includes.first_message.row.position, 1);
      assert.isNull(channels.empty.includes.first_message);
    });

    it("includes the row a skip leaves first, and null for a field holding none", () => {
      const {noteIds} = team("team", [true, true, true]);

      const [included] = QueryKernel.run(
        term(TEAM, {include: {no_note: term(NOTE), second_note: term(NOTE)}}),
      );

      assert.equal(included.includes.second_note.row.id, noteIds[1]);
      assert.isNull(included.includes.no_note);
    });

    it("includes a related row under a derived set's rows", () => {
      const roomId = room("general");
      const authorId = id("a");

      LocalDatabase.putRow(AUTHOR, {id: authorId});
      post(roomId, authorId);

      const [general] = QueryKernel.run(
        term(ROOM, {
          include: {
            recent_messages: term(POST, {include: {author: term(AUTHOR)}}),
          },
        }),
      );

      const [message] = general.includes.recent_messages;

      assert.equal(message.includes.author.row.id, authorId);
    });

    it("includes what a derived set's definition includes", () => {
      const roomId = room("general");
      const authorId = id("a");

      LocalDatabase.putRow(AUTHOR, {id: authorId});
      post(roomId, authorId);

      const [general] = QueryKernel.run(
        term(ROOM, {include: {authored_messages: term(POST)}}),
      );

      const [message] = general.includes.authored_messages;

      assert.deepEqual(Object.keys(message.includes), ["author"]);
      assert.equal(message.includes.author.row.id, authorId);
    });

    it("includes the rows of the branch an if chooses, and none for null", () => {
      room("general", 3);
      room("random", 2);

      const rooms = byName(
        QueryKernel.run(
          term(ROOM, {include: {nothing: term(POST), picked: term(POST)}}),
        ),
      );

      assert.equal(rooms.general.includes.picked.length, 1);
      assert.equal(rooms.random.includes.picked.length, 2);
      assert.deepEqual(rooms.general.includes.nothing, []);
      assert.deepEqual(rooms.random.includes.nothing, []);
    });

    it("includes a derived value under a related row", () => {
      channel("general", [1, 2, 3]);

      const {teamId} = team("team", []);
      const playerId = id("p");

      LocalDatabase.putRow(PLAYER, {
        id: playerId,
        kind: "guest",
        member_id: null,
        score: 7,
      });

      LocalDatabase.addFact(TEAM, "players", teamId, playerId);

      const messages = term(MESSAGE, {
        include: {later_count: null, tier: null},
        sort: [
          ["position", "asc"],
          ["id", "asc"],
        ],
      });

      const [general] = QueryKernel.run(term(CHANNEL, {include: {messages}}));

      const [included] = QueryKernel.run(
        term(TEAM, {
          include: {players: term(PLAYER, {include: {ratio: null}})},
        }),
      );

      assert.deepEqual(
        general.includes.messages.map((node) => [
          node.includes.later_count,
          node.includes.tier,
        ]),
        [
          [2, "low"],
          [1, "low"],
          [0, "low"],
        ],
      );

      assert.equal(included.includes.players[0].includes.ratio, 7);
    });

    it("includes a derived value under a derived set's rows", () => {
      channel("general", [1, 2, 3]);

      const [general] = QueryKernel.run(
        term(CHANNEL, {
          include: {
            recent_messages: term(MESSAGE, {include: {later_count: null}}),
          },
        }),
      );

      assert.deepEqual(
        general.includes.recent_messages.map((node) => [
          node.row.position,
          node.includes.later_count,
        ]),
        [
          [3, 0],
          [2, 1],
        ],
      );
    });

    // The client holds only the rows its session may read, so a row it does not hold is not among
    // a derived set's rows.
    it("leaves a row the client does not hold out of an included derived set", () => {
      const {noteIds} = team("tagged", [true, false]);

      LocalDatabase.deleteRow(NOTE, noteIds[1]);

      const [included] = QueryKernel.run(
        term(TEAM, {include: {picked_notes: term(NOTE)}}),
      );

      assert.deepEqual(
        included.includes.picked_notes.map((node) => [
          node.row.id,
          node.includes,
        ]),
        [[noteIds[0], {tags: [], team: {includes: {}, row: included.row}}]],
      );
    });
  });

  // Mirrors the interpreter's "run/3 - comparing attributes" describe case for case.
  describe("matches() - comparing attributes", () => {
    const BOOKING = "MyApp.Booking";

    const accounts = {
      ada: {count: 1, id: "a1", priority: 3, rating: 1.5, username: "ada"},
      bob: {count: 5, id: "a2", priority: 5, rating: 4.5, username: "bob"},
      cleo: {
        count: 9,
        id: "a3",
        priority: null,
        rating: null,
        username: "cleo",
      },
      dan: {count: 2, id: "a4", priority: 1, rating: 2.0, username: "dan"},
    };

    const namesMatching = (filter) =>
      Object.values(accounts)
        .filter((row) => matches(row, filter))
        .map((row) => row.username);

    const idsMatching = (rows, filter, entityType = null) =>
      rows
        .filter((row) => matches(row, filter, entityType))
        .map((row) => row.id);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [BOOKING]: {
            attributes: {id: "id", level: "enum", priority: "enum"},
            enumValues: {
              level: ["low", "medium", "high"],
              priority: ["low", "medium", "high"],
            },
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    it("matches rows whose attribute is below another", () => {
      assert.deepEqual(
        namesMatching([["count", "<", {attribute: "priority"}]]),
        ["ada"],
      );
    });

    it("matches rows whose attribute is at or above another", () => {
      assert.deepEqual(
        namesMatching([["count", ">=", {attribute: "priority"}]]),
        ["bob", "dan"],
      );
    });

    it("matches rows whose attributes are equal", () => {
      assert.deepEqual(
        namesMatching([["count", "==", {attribute: "priority"}]]),
        ["bob"],
      );
    });

    it("matches rows whose attributes differ, a missing one included", () => {
      assert.deepEqual(
        namesMatching([["count", "!=", {attribute: "priority"}]]),
        ["ada", "cleo", "dan"],
      );
    });

    // Cleo has no priority, so no spelling of the comparison reaches her. A missing value reads as
    // 0 here and sorts after a number on the server, so each tier would let one pair of spellings
    // through if it compared the missing value at all - the four keep the two suites alike.
    it("passes over a row missing either side of an ordering comparison", () => {
      assert.deepEqual(
        namesMatching([["count", "<=", {attribute: "priority"}]]),
        ["ada", "bob"],
      );

      assert.deepEqual(
        namesMatching([["priority", ">=", {attribute: "count"}]]),
        ["ada", "bob"],
      );

      assert.deepEqual(
        namesMatching([["count", ">=", {attribute: "priority"}]]),
        ["bob", "dan"],
      );

      assert.deepEqual(
        namesMatching([["priority", "<=", {attribute: "count"}]]),
        ["bob", "dan"],
      );
    });

    it("matches two missing attributes as equal", () => {
      const rows = [
        {ends_on: null, id: "unset", starts_on: null},
        {ends_on: null, id: "half_set", starts_on: "2026-03-01"},
        {ends_on: "2026-03-01", id: "both_set", starts_on: "2026-03-01"},
      ];

      assert.deepEqual(
        idsMatching(rows, [["starts_on", "==", {attribute: "ends_on"}]]),
        ["unset", "both_set"],
      );

      assert.deepEqual(
        idsMatching(rows, [["starts_on", "!=", {attribute: "ends_on"}]]),
        ["half_set"],
      );
    });

    it("compares two dates", () => {
      const rows = [
        {ends_on: "2026-03-01", id: "reversed", starts_on: "2026-03-05"},
        {ends_on: "2026-03-05", id: "ordered", starts_on: "2026-03-01"},
      ];

      assert.deepEqual(
        idsMatching(rows, [["ends_on", "<", {attribute: "starts_on"}]]),
        ["reversed"],
      );
    });

    it("compares an integer with a float", () => {
      assert.deepEqual(namesMatching([["count", "<", {attribute: "rating"}]]), [
        "ada",
      ]);

      assert.deepEqual(
        namesMatching([["count", "==", {attribute: "rating"}]]),
        ["dan"],
      );
    });

    it("compares a big integer with a float the way the database does", () => {
      const row = {count: 9007199254740993n, rating: 9007199254740992};

      assert.isTrue(matches(row, [["count", "==", {attribute: "rating"}]]));
      assert.isFalse(matches(row, [["count", "!=", {attribute: "rating"}]]));
      assert.isFalse(matches(row, [["count", ">", {attribute: "rating"}]]));
      assert.isTrue(matches(row, [["rating", ">=", {attribute: "count"}]]));
    });

    it("compares a BigInt no column can hold with a float exactly", () => {
      const row = {cap: 18446744073709551616n, rating: 18446744073709551616};

      assert.isTrue(matches(row, [["cap", "==", {attribute: "rating"}]]));

      assert.isFalse(
        matches({...row, cap: 18446744073709551617n}, [
          ["cap", "==", {attribute: "rating"}],
        ]),
      );

      assert.isFalse(
        matches({...row, rating: NaN}, [["cap", "==", {attribute: "rating"}]]),
      );
    });

    it("finds a float in a list holding the big integer it rounds from", () => {
      const row = {rating: 9007199254740992};

      assert.isTrue(matches(row, [["rating", "in", [9007199254740993n]]]));
      assert.isFalse(matches(row, [["rating", "not_in", [9007199254740993n]]]));
    });

    // Declared order, not label order: "high" is after "medium" in the declared list and before it
    // as a string, so a label comparison would match nothing here.
    it("compares two enums by their declared position", () => {
      const rows = [
        {id: "above", level: "high", priority: "medium"},
        {id: "below", level: "low", priority: "medium"},
        {id: "level", level: "medium", priority: "medium"},
      ];

      assert.deepEqual(
        idsMatching(rows, [["level", ">", {attribute: "priority"}]], BOOKING),
        ["above"],
      );

      assert.deepEqual(
        idsMatching(rows, [["level", "<=", {attribute: "priority"}]], BOOKING),
        ["below", "level"],
      );
    });

    // Mango and mango share a key, so the values settle it - and Łódź folds to lodz, before m.
    it("compares two strings by their keys, then by their values", () => {
      const rows = [
        {
          bio: "mango",
          bio$sort: "mango",
          id: "Mango",
          username: "Mango",
          username$sort: "mango",
        },
        {
          bio: "apple",
          bio$sort: "apple",
          id: "Zebra",
          username: "Zebra",
          username$sort: "zebra",
        },
        {
          bio: "m",
          bio$sort: "m",
          id: "Łódź",
          username: "Łódź",
          username$sort: "lodz",
        },
      ];

      assert.deepEqual(
        idsMatching(rows, [["username", "<", {attribute: "bio"}]]),
        ["Mango", "Łódź"],
      );

      assert.deepEqual(
        idsMatching(rows, [["username", ">", {attribute: "bio"}]]),
        ["Zebra"],
      );
    });

    it("matches an attribute comparison inside an alternative", () => {
      const filter = [
        {
          or: [
            [["count", "<", {attribute: "priority"}]],
            [["username", "==", "cleo"]],
          ],
        },
      ];

      assert.deepEqual(namesMatching(filter), ["ada", "cleo"]);
    });
  });

  // Mirrors the interpreter's "run/3 - comparing enums" describe case for case. The rows hold
  // labels the way the wire spells them, and the type is named so the kernel reads the declared
  // list off the model - which is what makes :high come after :medium rather than before it.
  describe("matches() - comparing enums", () => {
    const TICKET = "MyApp.Ticket";

    const tickets = {
      a: {id: "t1", priority: "medium", title: "a"},
      b: {id: "t2", priority: "high", title: "b"},
      c: {id: "t3", priority: "low", title: "c"},
      d: {id: "t4", priority: null, title: "d"},
    };

    const titlesMatching = (filter) =>
      Object.values(tickets)
        .filter((row) => matches(row, filter, TICKET))
        .map((row) => row.title);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TICKET]: {
            attributes: {id: "id", priority: "enum", title: "string"},
            enumValues: {priority: ["low", "medium", "high"]},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
    });

    it("matches values at or after a declared value", () => {
      assert.deepEqual(titlesMatching([["priority", ">=", "medium"]]), [
        "a",
        "b",
      ]);
    });

    it("matches values before a declared value", () => {
      assert.deepEqual(titlesMatching([["priority", "<", "medium"]]), ["c"]);
    });

    // Compared as labels, "high" sorts before "medium" and would drop out - so only the order the
    // alternative's predicate is collected for keeps it.
    it("compares an enum inside an alternative by its declared position", () => {
      const filter = [
        {or: [[["priority", ">=", "medium"]], [["title", "==", "d"]]]},
      ];

      assert.deepEqual(titlesMatching(filter), ["a", "b", "d"]);
    });

    it("passes over an unset enum", () => {
      assert.deepEqual(titlesMatching([["priority", ">=", "low"]]), [
        "a",
        "b",
        "c",
      ]);
    });
  });

  // Mirrors the reference's "run/3 - comparing strings" case for case: a bound is a position in
  // the list `sort` renders, and the key beside the value is what puts it there.
  describe("matches() - comparing strings", () => {
    const rows = [
      {id: "t1", title: "Zürich", title$sort: "zurich"},
      {id: "t2", title: "Łódź", title$sort: "lodz"},
      {id: "t3", title: "apple", title$sort: "apple"},
      {id: "t4", title: "Mango", title$sort: "mango"},
      {id: "t5", title: "Zebra", title$sort: "zebra"},
      {id: "t6", title: "zebra", title$sort: "zebra"},
    ];

    const titlesMatching = (filter) =>
      rows
        .filter((row) => matches(row, filter))
        .map((row) => row.title)
        .sort();

    it("matches values at or after a bound by their key", () => {
      assert.deepStrictEqual(titlesMatching([["title", ">=", "m"]]), [
        "Mango",
        "Zebra",
        "Zürich",
        "zebra",
      ]);
    });

    it("matches values before a bound by their key", () => {
      assert.deepStrictEqual(titlesMatching([["title", "<", "m"]]), [
        "apple",
        "Łódź",
      ]);
    });

    it("settles a bound that shares a key by the value itself", () => {
      assert.deepStrictEqual(titlesMatching([["title", ">", "Zebra"]]), [
        "Zürich",
        "zebra",
      ]);
    });

    it("passes over an unset string", () => {
      const row = {id: "t7", title: null, title$sort: null};

      assert.isFalse(matches(row, [["title", ">=", "a"]]));
    });

    // JavaScript's < puts a character above U+FFFF before U+E000 to U+FFFF, the server after.
    it("matches a character above U+FFFF after a bound from U+E000 to U+FFFF", () => {
      const row = {id: "t9", title: "😀", title$sort: "😀"};

      assert.isTrue(matches(row, [["title", ">", "\uFFFD"]]));
      assert.isFalse(matches(row, [["title", "<", "\uFFFD"]]));
    });

    // No key beside the value means the attribute is not a string, so the comparison is the
    // ordinary one - an integer never grows a companion.
    it("compares a value carrying no key raw", () => {
      const row = {id: "t8", position: 7};

      assert.isTrue(matches(row, [["position", ">=", 3]]));
      assert.isFalse(matches(row, [["position", ">=", 9]]));
    });
  });

  describe("matches() - searches", () => {
    const CHANNEL = "MyApp.Channel";
    const MESSAGE = "MyApp.Message";

    const titles = ["José", "JOSEPH", "jo_x", "50% off", "Straße"];

    const titlesMatching = (filter, extraTitles = []) =>
      [...titles, ...extraTitles]
        .map((title, index) => ({id: `t${index}`, title}))
        .filter((row) => matches(row, filter))
        .map((row) => row.title)
        .sort();

    const matchingIds = (entityType, filter) =>
      Object.values(LocalDatabase.getTable(entityType))
        .filter((row) => matches(row, filter, entityType))
        .map((row) => row.id)
        .sort();

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [CHANNEL]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            inverses: {
              messages: {
                forward: "channel",
                reference: true,
                sort: [["position", "asc"]],
                toMany: true,
                type: MESSAGE,
              },
            },
            relationships: {},
            serverOnly: [],
          },
          [MESSAGE]: {
            attributes: {body: "string", id: "id", position: "integer"},
            enumValues: {},
            relationships: {
              channel: {optional: true, toMany: false, type: CHANNEL},
            },
            serverOnly: [],
          },
        },
      };

      Model.reset();
      LocalDatabase.reset();
    });

    it("matches a loose prefix, ignoring case and accents", () => {
      assert.deepStrictEqual(
        titlesMatching([["title", "starts_with", "jose"]]),
        ["JOSEPH", "José"],
      );
    });

    it("matches an exact prefix byte for byte", () => {
      assert.deepStrictEqual(
        titlesMatching([["title", "starts_with_exact", "JO"]]),
        ["JOSEPH"],
      );
    });

    it("matches a loose substring, folding letters a sort key spells out", () => {
      assert.deepStrictEqual(
        titlesMatching([["title", "contains", "STRASSE"]]),
        ["Straße"],
      );
    });

    it("matches an exact substring byte for byte", () => {
      assert.deepStrictEqual(
        titlesMatching([["title", "contains_exact", "ß"]]),
        ["Straße"],
      );

      assert.deepStrictEqual(
        titlesMatching([["title", "contains_exact", "SS"]]),
        [],
      );
    });

    it("reads % and _ in the term as plain characters", () => {
      assert.deepStrictEqual(titlesMatching([["title", "contains", "%"]]), [
        "50% off",
      ]);

      assert.deepStrictEqual(
        titlesMatching([["title", "starts_with", "jo_"]]),
        ["jo_x"],
      );
    });

    it("reads a backslash in the term as a plain character", () => {
      assert.deepStrictEqual(
        titlesMatching([["title", "contains", "\\"]], ["a\\b"]),
        ["a\\b"],
      );

      assert.deepStrictEqual(
        titlesMatching([["title", "contains_exact", "a\\b"]], ["a\\b"]),
        ["a\\b"],
      );
    });

    it("matches every row with a value for an empty term", () => {
      assert.deepStrictEqual(titlesMatching([["title", "contains", ""]]), [
        "50% off",
        "JOSEPH",
        "José",
        "Straße",
        "jo_x",
      ]);
    });

    // A row filed without the field holds no value for it either.
    it("passes over an unset string, for an empty term too", () => {
      const rows = [
        {id: "t7", title: null},
        {id: "t8"},
        {id: "t9", title: "ada"},
      ];

      const ids = rows
        .filter((row) => matches(row, [["title", "contains", ""]]))
        .map((row) => row.id);

      assert.deepStrictEqual(ids, ["t9"]);
    });

    it("matches a substring past the sort key's 64 bytes", () => {
      const longTitle = "x".repeat(70) + " Zürich";

      assert.deepStrictEqual(
        titlesMatching([["title", "contains", "zurich"]], [longTitle]),
        [longTitle],
      );
    });

    // The two values share their first 64 folded bytes, which is all the sort key holds.
    it("matches a prefix longer than the sort key's 64 bytes by the whole value", () => {
      const matching = "Ab".repeat(40);
      const filter = [["title", "starts_with", "ab".repeat(34)]];

      assert.deepStrictEqual(
        titlesMatching(filter, [matching, "Ab".repeat(33) + "Zz"]),
        [matching],
      );
    });

    it("matches a search for another attribute's value", () => {
      LocalDatabase.putRow(CHANNEL, {id: "c1", name: "general"});

      LocalDatabase.putRow(MESSAGE, {
        body: "A General update",
        channel_id: "c1",
        id: "m1",
        position: 1,
      });

      LocalDatabase.putRow(MESSAGE, {
        body: "random",
        channel_id: "c1",
        id: "m2",
        position: 2,
      });

      const filter = [["body", "contains", {attribute: ["channel", "name"]}]];

      assert.deepStrictEqual(matchingIds(MESSAGE, filter), ["m1"]);
    });

    it("matches a search inside a quantifier", () => {
      LocalDatabase.putRow(CHANNEL, {id: "c1", name: "general"});
      LocalDatabase.putRow(CHANNEL, {id: "c2", name: "random"});

      LocalDatabase.putRow(MESSAGE, {
        body: "weekly update",
        channel_id: "c1",
        id: "m1",
        position: 1,
      });

      LocalDatabase.putRow(MESSAGE, {
        body: "hello",
        channel_id: "c2",
        id: "m2",
        position: 1,
      });

      const filter = [
        {
          filter: [["body", "contains", "UPDATE"]],
          quantifier: "any",
          source: ["messages"],
        },
      ];

      assert.deepStrictEqual(matchingIds(CHANNEL, filter), ["c1"]);
    });
  });

  // Mirrors the interpreter's "run/3 - quantifiers" describes case for case and in the same order.
  // Its read-policy case reads here as a row the client does not hold, which is how a row the
  // session may not read looks to the browser.
  describe("matches() - quantifiers", () => {
    const BOX = "MyApp.Box";
    const CHANNEL = "MyApp.Channel";
    const GADGET = "MyApp.Gadget";
    const ITEM = "MyApp.Item";
    const LABEL = "MyApp.Label";
    const MESSAGE = "MyApp.Message";
    const POST = "MyApp.Post";
    const SHELF = "MyApp.Shelf";
    const TOPIC = "MyApp.Topic";

    const matchingIds = (entityType, filter) =>
      Object.values(LocalDatabase.getTable(entityType))
        .filter((row) => matches(row, filter, entityType))
        .map((row) => row.id)
        .sort();

    const quantifier = (kind, source, filter = []) => ({
      filter,
      quantifier: kind,
      source,
    });

    const outer = (levels, name) => ({name, outer: levels});

    const message = (id, channelId, body, position) =>
      LocalDatabase.putRow(MESSAGE, {
        body,
        body$sort: body,
        channel_id: channelId,
        id,
        position,
      });

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [BOX]: {
            attributes: {id: "id"},
            enumValues: {},
            relationships: {items: {toMany: true, type: ITEM}},
            serverOnly: [],
          },
          [CHANNEL]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            inverses: {
              messages: {
                forward: "channel",
                reference: true,
                sort: [["position", "asc"]],
                toMany: true,
                type: MESSAGE,
              },
              topic: {
                forward: "channel",
                reference: true,
                sort: [],
                toMany: false,
                type: TOPIC,
              },
            },
            relationships: {},
            serverOnly: [],
          },
          [GADGET]: {
            attributes: {id: "id", priority: "enum"},
            enumValues: {priority: ["low", "medium", "high"]},
            relationships: {},
            serverOnly: [],
          },
          [ITEM]: {
            attributes: {b: "integer", id: "id"},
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
                type: MESSAGE,
              },
            },
            relationships: {},
            serverOnly: [],
          },
          [MESSAGE]: {
            attributes: {body: "string", id: "id", position: "integer"},
            enumValues: {},
            relationships: {
              channel: {optional: true, toMany: false, type: CHANNEL},
              labels: {toMany: true, type: LABEL},
            },
            serverOnly: [],
          },
          [POST]: {
            attributes: {body: "string", id: "id"},
            enumValues: {},
            inverses: {
              replies: {
                forward: "parent",
                reference: true,
                sort: [],
                toMany: true,
                type: POST,
              },
            },
            relationships: {
              parent: {optional: true, toMany: false, type: POST},
            },
            serverOnly: [],
          },
          [SHELF]: {
            attributes: {floor: "enum", id: "id"},
            enumValues: {floor: ["low", "medium", "high"]},
            relationships: {items: {toMany: true, type: GADGET}},
            serverOnly: [],
          },
          [TOPIC]: {
            attributes: {id: "id", summary: "string"},
            enumValues: {},
            relationships: {
              channel: {optional: true, toMany: false, type: CHANNEL},
            },
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();
      Overlay.reset();

      LocalDatabase.putRow(CHANNEL, {
        id: "general",
        name: "general",
        name$sort: "general",
      });
      LocalDatabase.putRow(CHANNEL, {
        id: "random",
        name: "random",
        name$sort: "random",
      });
      LocalDatabase.putRow(CHANNEL, {
        id: "quiet",
        name: "quiet",
        name$sort: "quiet",
      });

      message("hi", "general", "hi", 1);
      message("there", "general", "there", 3);
      message("bye", "random", "bye", 2);

      LocalDatabase.putRow(LABEL, {
        id: "urgent",
        name: "urgent",
        name$sort: "urgent",
      });
      LocalDatabase.putRow(LABEL, {
        id: "later",
        name: "later",
        name$sort: "later",
      });

      LocalDatabase.replaceFacts(MESSAGE, "labels", "hi", ["urgent", "later"]);
      LocalDatabase.replaceFacts(MESSAGE, "labels", "bye", ["later"]);
      LocalDatabase.replaceFacts(LABEL, "messages", "urgent", ["hi"]);
      LocalDatabase.replaceFacts(LABEL, "messages", "later", ["bye", "hi"]);
    });

    afterEach(() => {
      Overlay.reset();
    });

    it("answers any over an inverse of a to-one", () => {
      const filter = [quantifier("any", ["messages"], [["position", ">", 2]])];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["general"]);
    });

    it("answers none over an inverse of a to-one", () => {
      const filter = [quantifier("none", ["messages"], [["position", ">", 2]])];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["quiet", "random"]);
    });

    it("answers all over an inverse of a to-one, an empty set holding", () => {
      const filter = [quantifier("all", ["messages"], [["position", ">", 1]])];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["quiet", "random"]);
    });

    it("answers a quantifier with no condition", () => {
      assert.deepEqual(
        matchingIds(CHANNEL, [quantifier("any", ["messages"])]),
        ["general", "random"],
      );

      assert.deepEqual(
        matchingIds(CHANNEL, [quantifier("none", ["messages"])]),
        ["quiet"],
      );
    });

    it("answers any over a stored to-many", () => {
      const filter = [
        quantifier("any", ["labels"], [["name", "==", "urgent"]]),
      ];

      assert.deepEqual(matchingIds(MESSAGE, filter), ["hi"]);
    });

    it("answers any and all over an inverse of a to-many", () => {
      assert.deepEqual(
        matchingIds(LABEL, [
          quantifier("any", ["messages"], [["position", ">", 1]]),
        ]),
        ["later"],
      );

      assert.deepEqual(
        matchingIds(LABEL, [
          quantifier("all", ["messages"], [["position", "<", 2]]),
        ]),
        ["urgent"],
      );
    });

    // One any is one related row: no message of general is both hi and at position 3, while one is
    // hi and another is at 3.
    it("reads one related row per any", () => {
      const oneRow = [
        quantifier(
          "any",
          ["messages"],
          [
            ["body", "==", "hi"],
            ["position", "==", 3],
          ],
        ),
      ];

      const twoRows = [
        quantifier("any", ["messages"], [["body", "==", "hi"]]),
        quantifier("any", ["messages"], [["position", "==", 3]]),
      ];

      assert.deepEqual(matchingIds(CHANNEL, oneRow), []);
      assert.deepEqual(matchingIds(CHANNEL, twoRows), ["general"]);
    });

    it("compares a related row reached through a to-one with the row above", () => {
      message("loose", null, "loose", 1);

      const filter = [
        quantifier(
          "any",
          ["channel", "messages"],
          [["position", ">", {attribute: outer(1, "position")}]],
        ),
      ];

      assert.deepEqual(matchingIds(MESSAGE, filter), ["hi"]);
    });

    it("answers a set behind a to-one that reads no row as empty", () => {
      message("loose", null, "loose", 1);
      message("stray", "gone", "stray", 1);

      const source = ["channel", "messages"];

      assert.deepEqual(matchingIds(MESSAGE, [quantifier("none", source)]), [
        "loose",
        "stray",
      ]);

      assert.deepEqual(
        matchingIds(MESSAGE, [
          quantifier("all", source, [["position", ">", 9]]),
        ]),
        ["loose", "stray"],
      );
    });

    it("compares a related row with a path of the row above", () => {
      LocalDatabase.putRow(LABEL, {
        id: "general_label",
        name: "general",
        name$sort: "general",
      });

      LocalDatabase.replaceFacts(MESSAGE, "labels", "there", ["general_label"]);

      const filter = [
        quantifier(
          "any",
          ["labels"],
          [["name", "==", {attribute: outer(1, ["channel", "name"])}]],
        ),
      ];

      assert.deepEqual(matchingIds(MESSAGE, filter), ["there"]);
    });

    it("matches a condition reading a row bound around it", () => {
      LocalDatabase.putRow(LABEL, {
        id: "bye_label",
        name: "bye",
        name$sort: "bye",
      });
      LocalDatabase.replaceFacts(MESSAGE, "labels", "bye", [
        "later",
        "bye_label",
      ]);

      const filter = [
        quantifier(
          "any",
          ["messages"],
          [
            quantifier(
              "any",
              ["labels"],
              [["name", "==", {attribute: outer(1, "body")}]],
            ),
          ],
        ),
      ];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["random"]);
    });

    it("matches a condition reading the queried row two quantifiers out", () => {
      LocalDatabase.putRow(LABEL, {
        id: "general_label",
        name: "general",
        name$sort: "general",
      });

      LocalDatabase.replaceFacts(MESSAGE, "labels", "hi", [
        "urgent",
        "later",
        "general_label",
      ]);

      const filter = [
        quantifier(
          "any",
          ["messages"],
          [
            quantifier(
              "any",
              ["labels"],
              [["name", "==", {attribute: outer(2, "name")}]],
            ),
          ],
        ),
      ];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["general"]);
    });

    it("reads a set of the row above from inside a quantifier", () => {
      const filter = [
        quantifier(
          "any",
          ["messages"],
          [
            quantifier("any", outer(1, ["messages"]), [
              ["position", ">", {attribute: outer(1, "position")}],
            ]),
          ],
        ),
      ];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["general"]);
    });

    it("reads an attribute of the row above on the left", () => {
      const filter = [
        quantifier("any", ["messages"], [[outer(1, "name"), "==", "general"]]),
      ];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["general"]);
    });

    it("takes a quantifier as an alternative", () => {
      const filter = [
        {
          or: [
            [["name", "==", "quiet"]],
            [quantifier("any", ["messages"], [["position", ">", 2]])],
          ],
        },
      ];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["general", "quiet"]);
    });

    // Mirrors the interpreter's "run/3 - quantifiers through sets" describe: general's hi carries
    // urgent and later, random's bye carries later, and quiet has no message for a source to go
    // through.
    it("answers any, none and all over the rows every path reaches", () => {
      const through = (kind, filter) => [
        quantifier(kind, ["messages", "labels"], filter),
      ];

      assert.deepEqual(
        matchingIds(CHANNEL, through("any", [["name", "==", "urgent"]])),
        ["general"],
      );

      assert.deepEqual(
        matchingIds(CHANNEL, through("none", [["name", "==", "urgent"]])),
        ["quiet", "random"],
      );

      assert.deepEqual(
        matchingIds(CHANNEL, through("all", [["name", "==", "later"]])),
        ["quiet", "random"],
      );
    });

    it("reads a source through an inverse holding one row, and none through a missing to-one", () => {
      LocalDatabase.putRow(TOPIC, {
        channel_id: "general",
        id: "welcome",
        summary: "welcome",
      });

      message("orphan", null, "orphan", 5);

      const topicFilter = [
        quantifier(
          "any",
          ["topic", "channel", "messages"],
          [["body", "==", "hi"]],
        ),
      ];

      const orphanFilter = [
        quantifier("any", ["channel", "messages"], [["body", "==", "orphan"]]),
      ];

      assert.deepEqual(matchingIds(CHANNEL, topicFilter), ["general"]);
      assert.deepEqual(matchingIds(MESSAGE, orphanFilter), []);
    });

    it("matches a label through the messages it shares with another label", () => {
      const filter = [
        quantifier("any", ["messages", "labels"], [["name", "==", "later"]]),
      ];

      assert.deepEqual(matchingIds(LABEL, filter), ["later", "urgent"]);
    });

    it("answers over a self-referencing inverse, comparing a reply with its parent", () => {
      LocalDatabase.putRow(POST, {body: "echo", id: "parent", parent_id: null});
      LocalDatabase.putRow(POST, {
        body: "echo",
        id: "echo_reply",
        parent_id: "parent",
      });
      LocalDatabase.putRow(POST, {body: "other", id: "other", parent_id: null});
      LocalDatabase.putRow(POST, {
        body: "reply",
        id: "other_reply",
        parent_id: "other",
      });

      const filter = [
        quantifier(
          "any",
          ["replies"],
          [["body", "==", {attribute: outer(1, "body")}]],
        ),
      ];

      assert.deepEqual(matchingIds(POST, filter), ["parent"]);
    });

    // An ordering comparison passes over null and an inequality matches it, so a related row with
    // no value fails all of an ordering condition.
    it("reads a missing value of a related row the way it reads one of the row", () => {
      LocalDatabase.putRow(BOX, {id: "box"});
      LocalDatabase.putRow(ITEM, {b: null, id: "unset"});
      LocalDatabase.putRow(ITEM, {b: 7, id: "seven"});
      LocalDatabase.replaceFacts(BOX, "items", "box", ["unset", "seven"]);

      assert.deepEqual(
        matchingIds(BOX, [quantifier("any", ["items"], [["b", "!=", 7]])]),
        ["box"],
      );

      assert.deepEqual(
        matchingIds(BOX, [quantifier("all", ["items"], [["b", ">", 1]])]),
        [],
      );

      assert.deepEqual(
        matchingIds(BOX, [quantifier("any", ["items"], [["b", ">", 1]])]),
        ["box"],
      );
    });

    // "high" sorts before "medium" as it is spelled, after it in the declared list.
    it("compares an enum of the related row with one of the row above by declared position", () => {
      LocalDatabase.putRow(SHELF, {floor: "medium", id: "medium_floor"});
      LocalDatabase.putRow(SHELF, {floor: "high", id: "high_floor"});
      LocalDatabase.putRow(GADGET, {id: "high", priority: "high"});
      LocalDatabase.putRow(GADGET, {id: "medium", priority: "medium"});
      LocalDatabase.replaceFacts(SHELF, "items", "medium_floor", ["high"]);
      LocalDatabase.replaceFacts(SHELF, "items", "high_floor", ["medium"]);

      const query = [
        quantifier(
          "any",
          ["items"],
          [["priority", ">", {attribute: outer(1, "floor")}]],
        ),
      ];

      const flipped = [
        quantifier(
          "any",
          ["items"],
          [[outer(1, "floor"), "<", {attribute: "priority"}]],
        ),
      ];

      assert.deepEqual(matchingIds(SHELF, query), ["medium_floor"]);
      assert.deepEqual(matchingIds(SHELF, flipped), ["medium_floor"]);
    });

    // "apple" sorts before "Mango" by its sort key and after it character by character - random's
    // bye sorts before random either way.
    it("compares a string of the related row with one of the row above by sort key", () => {
      LocalDatabase.putRow(CHANNEL, {
        id: "mango",
        name: "Mango",
        name$sort: "mango",
      });
      message("apple", "mango", "apple", 1);

      const filter = [
        quantifier(
          "any",
          ["messages"],
          [["body", "<", {attribute: outer(1, "name")}]],
        ),
      ];

      assert.deepEqual(matchingIds(CHANNEL, filter), ["mango", "random"]);
    });

    it("leaves a pair naming a row the client does not hold out of the set", () => {
      LocalDatabase.putRow(BOX, {id: "box"});
      LocalDatabase.putRow(ITEM, {b: 7, id: "seven"});
      LocalDatabase.replaceFacts(BOX, "items", "box", ["seven", "absent"]);

      assert.deepEqual(
        matchingIds(BOX, [quantifier("all", ["items"], [["b", ">", 1]])]),
        ["box"],
      );
    });

    it("answers at once over a pending write moving a related row into the set", () => {
      const batch = new Batch("messages");

      batch.append({
        entity_id: "bye",
        entity_type: MESSAGE,
        new_data: {channel_id: "quiet"},
        op: "update",
        stamp: 1_756_100_000_123 * 1000,
      });

      Overlay.push(batch);

      assert.deepEqual(
        matchingIds(CHANNEL, [quantifier("none", ["messages"])]),
        ["random"],
      );

      assert.deepEqual(
        matchingIds(CHANNEL, [
          quantifier("any", ["messages"], [["body", "==", "bye"]]),
        ]),
        ["quiet"],
      );
    });

    it("throws on a quantifier when no entity type is given", () => {
      assert.throws(
        () => matches({id: "general"}, [quantifier("any", ["messages"])]),
        HologramRuntimeError,
        "a filter with a path or a quantifier needs the entity type of the rows it matches",
      );
    });
  });

  // A row the session may not read never reaches its database, so a row the database lacks covers
  // both a row that is not there and one the session may not see.
  describe("matches() - paths", () => {
    const CHANNEL = "MyApp.Channel";
    const MESSAGE = "MyApp.Message";
    const ORG = "MyApp.Org";

    const messages = [
      {channel_id: "c1", created_on: "2026-02-01", id: "m1"},
      {channel_id: "c2", created_on: "2025-12-01", id: "m2"},
      {channel_id: null, created_on: "2026-02-01", id: "m3"},
      {channel_id: "gone", created_on: "2026-02-01", id: "m4"},
    ];

    const idsMatching = (filter, rows = messages) =>
      rows.filter((row) => matches(row, filter, MESSAGE)).map((row) => row.id);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [CHANNEL]: {
            attributes: {
              archived: "boolean",
              id: "id",
              kind: "enum",
              name: "string",
              opened_on: "date",
              rank: "integer",
              weight: "integer",
            },
            // Out of alphabetical order, so only the declared positions answer a comparison.
            enumValues: {kind: ["public", "group", "dm"]},
            relationships: {org: {toMany: false, type: ORG}},
            serverOnly: [],
          },
          [MESSAGE]: {
            attributes: {created_on: "date", id: "id"},
            enumValues: {},
            relationships: {channel: {toMany: false, type: CHANNEL}},
            serverOnly: [],
          },
          [ORG]: {
            attributes: {id: "id", name: "string"},
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      Model.reset();
      LocalDatabase.reset();

      LocalDatabase.putRow(CHANNEL, {
        archived: false,
        id: "c1",
        kind: "group",
        name: "Mango",
        name$sort: "mango",
        opened_on: "2026-01-01",
        org_id: "o1",
        rank: 5,
        weight: 9,
      });

      LocalDatabase.putRow(CHANNEL, {
        archived: true,
        id: "c2",
        kind: "dm",
        name: "apple",
        name$sort: "apple",
        opened_on: null,
        org_id: null,
        rank: 1,
        weight: 0,
      });

      LocalDatabase.putRow(ORG, {id: "o1", name: "acme", name$sort: "acme"});
    });

    afterEach(() => {
      LocalDatabase.reset();
    });

    it("matches a value one hop away", () => {
      assert.deepStrictEqual(
        idsMatching([[["channel", "archived"], "==", false]]),
        ["m1"],
      );
    });

    it("matches a value two hops away", () => {
      assert.deepStrictEqual(
        idsMatching([[["channel", "org", "name"], "==", "acme"]]),
        ["m1"],
      );
    });

    it("compares a path's enum by its declared position", () => {
      assert.deepStrictEqual(
        idsMatching([[["channel", "kind"], ">=", "group"]]),
        ["m1", "m2"],
      );
    });

    it("compares a path's date", () => {
      assert.deepStrictEqual(
        idsMatching([[["channel", "opened_on"], "<", "2026-06-01"]]),
        ["m1"],
      );
    });

    it("compares a path's string by its sort key", () => {
      assert.deepStrictEqual(idsMatching([[["channel", "name"], ">=", "M"]]), [
        "m1",
      ]);
    });

    it("compares a path with an attribute of the row", () => {
      assert.deepStrictEqual(
        idsMatching([
          ["created_on", ">", {attribute: ["channel", "opened_on"]}],
        ]),
        ["m1"],
      );
    });

    // m3 and m4 read nothing on either side - equal, the way two missing attributes of a row are,
    // and never ordered.
    it("compares two paths", () => {
      assert.deepStrictEqual(
        idsMatching([
          [["channel", "rank"], "==", {attribute: ["channel", "weight"]}],
        ]),
        ["m3", "m4"],
      );

      assert.deepStrictEqual(
        idsMatching([
          [["channel", "rank"], "<", {attribute: ["channel", "weight"]}],
        ]),
        ["m1"],
      );
    });

    it("matches a path inside an alternative", () => {
      const filter = [
        {
          or: [
            [[["channel", "archived"], "==", true]],
            [["channel_id", "==", null]],
          ],
        },
      ];

      assert.deepStrictEqual(idsMatching(filter), ["m2", "m3"]);
    });

    // m3 has no channel, so a path through it reads as missing, and each operator answers for it
    // what it answers for an attribute that holds nothing.
    it("passes a path through an empty relationship to the nil rules", () => {
      const held = messages.filter((row) => row.id !== "m4");

      assert.deepStrictEqual(
        idsMatching([[["channel", "archived"], "!=", false]], held),
        ["m2", "m3"],
      );

      assert.deepStrictEqual(
        idsMatching([[["channel", "archived"], "==", null]], held),
        ["m3"],
      );

      assert.deepStrictEqual(
        idsMatching([[["channel", "archived"], "not_in", [false]]], held),
        ["m2", "m3"],
      );

      assert.deepStrictEqual(
        idsMatching([[["channel", "rank"], ">", 0]], held),
        ["m1", "m2"],
      );
    });

    // m4 names a channel this database does not hold - a fill arrives in pieces - so the path reads
    // as missing there too.
    it("reads a reference to a row the database does not hold as missing", () => {
      const unheld = messages.filter((row) => row.id === "m4");

      assert.deepStrictEqual(
        idsMatching([[["channel", "archived"], "==", null]], unheld),
        ["m4"],
      );

      assert.deepStrictEqual(
        idsMatching([[["channel", "archived"], "==", false]], unheld),
        [],
      );
    });

    it("runs a filter through a path over the rows it holds", () => {
      for (const row of messages) {
        LocalDatabase.putRow(MESSAGE, row);
      }

      const term = {
        cardinality: "set",
        entity: MESSAGE,
        filter: [[["channel", "org", "name"], "==", "acme"]],
        include: {},
        skip: null,
        sort: [["id", "asc"]],
        take: null,
      };

      assert.deepStrictEqual(
        QueryKernel.run(term).map((node) => node.row.id),
        ["m1"],
      );
    });

    it("throws on a path when no entity type is given", () => {
      assert.throws(
        () => matches(messages[0], [[["channel", "archived"], "==", false]]),
        HologramRuntimeError,
        "a filter with a path or a quantifier needs the entity type of the rows it matches",
      );
    });
  });

  // A date or datetime is held as the wire spells it, and its year is as wide as it needs and
  // signed - so past years 0 to 9999 its characters stop ordering it, and the declared type is what
  // tells the kernel to compare the years as numbers, everywhere a query orders by one. The order
  // asserted is the server's: Date.compare/2 and DateTime.compare/2, and Postgres.
  describe("run() - dates and datetimes of any year", () => {
    const EVENT = "MyApp.Event";
    const SESSION = "MyApp.Session";
    const VENUE = "MyApp.Venue";

    const term = (overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity: EVENT,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const titles = (overrides) =>
      QueryKernel.run(term(overrides)).map((node) => node.row.title);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [EVENT]: {
            attributes: {
              ends_on: "date",
              held_at: "datetime",
              held_on: "date",
              id: "id",
              title: "string",
            },
            derived: {
              venue_opened_on: {
                definition: {name: ["venue", "opened_on"]},
                kind: "scalar",
                type: "date",
                values: null,
              },
            },
            enumValues: {},
            relationships: {
              sessions: {toMany: true, type: SESSION},
              venue: {toMany: false, type: VENUE},
            },
            serverOnly: [],
          },
          [SESSION]: {
            attributes: {id: "id", starts_on: "date"},
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
          [VENUE]: {
            attributes: {id: "id", opened_on: "date"},
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();

      LocalDatabase.putRow(VENUE, {id: "v1", opened_on: "10000-01-01"});
      LocalDatabase.putRow(VENUE, {id: "v2", opened_on: "9999-01-01"});

      LocalDatabase.putRow(SESSION, {id: "s1", starts_on: "10000-01-01"});
      LocalDatabase.putRow(SESSION, {id: "s2", starts_on: "9999-01-01"});

      for (const [id, title, heldOn, heldAt, endsOn, venueId] of [
        ["e1", "a", "9999-12-31", "2026-01-01T00:00:00.000000Z", null, "v2"],
        [
          "e2",
          "b",
          "-0001-06-01",
          "-0001-06-01T00:00:00.000000Z",
          "0000-01-01",
          "v1",
        ],
        ["e3", "c", "10000-01-01", null, null, null],
        [
          "e4",
          "d",
          "-0002-01-01",
          "0000-01-01T00:00:00.000000Z",
          "-0001-01-01",
          null,
        ],
        ["e5", "e", "0000-01-01", "-0002-06-01T00:00:00.000000Z", null, null],
      ]) {
        LocalDatabase.putRow(EVENT, {
          ends_on: endsOn,
          held_at: heldAt,
          held_on: heldOn,
          id,
          title,
          venue_id: venueId,
        });
      }

      LocalDatabase.addFact(EVENT, "sessions", "e1", "s1");
      LocalDatabase.addFact(EVENT, "sessions", "e2", "s2");
    });

    it("sorts by a date across year 0 and past 9999", () => {
      assert.deepEqual(titles({sort: [["held_on", "asc"]]}), [
        "d",
        "b",
        "e",
        "a",
        "c",
      ]);

      assert.deepEqual(titles({sort: [["held_on", "desc"]]}), [
        "c",
        "a",
        "e",
        "b",
        "d",
      ]);
    });

    it("sorts by a datetime across year 0, an unset one last", () => {
      assert.deepEqual(titles({sort: [["held_at", "asc"]]}), [
        "e",
        "b",
        "d",
        "a",
        "c",
      ]);
    });

    it("filters a date by a bound past 9999 and by one below 0", () => {
      assert.deepEqual(titles({filter: [["held_on", ">", "9999-01-01"]]}), [
        "a",
        "c",
      ]);

      assert.deepEqual(titles({filter: [["held_on", "<=", "-0001-12-31"]]}), [
        "b",
        "d",
      ]);

      assert.deepEqual(titles({filter: [["held_on", ">=", "0000-01-01"]]}), [
        "a",
        "c",
        "e",
      ]);

      assert.deepEqual(titles({filter: [["held_on", "<", "10000-01-01"]]}), [
        "a",
        "b",
        "d",
        "e",
      ]);
    });

    it("filters a datetime by a bound below 0", () => {
      const filter = [["held_at", ">", "-0002-01-01T00:00:00.000000Z"]];

      assert.deepEqual(titles({filter}), ["a", "b", "d", "e"]);
    });

    it("compares a date with another date attribute of the row", () => {
      const filter = [["held_on", "<", {attribute: "ends_on"}]];

      assert.deepEqual(titles({filter}), ["b", "d"]);
    });

    it("compares a date a path reaches", () => {
      const filter = [[["venue", "opened_on"], ">", "9999-12-31"]];

      assert.deepEqual(titles({filter}), ["b"]);
    });

    it("sorts and filters by a derived date", () => {
      const sort = [
        ["venue_opened_on", "asc"],
        ["id", "asc"],
      ];

      assert.deepEqual(titles({sort}), ["a", "b", "c", "d", "e"]);

      const filter = [["venue_opened_on", ">", "9999-06-01"]];

      assert.deepEqual(titles({filter}), ["b"]);
    });

    it("compares a date inside an alternative", () => {
      const filter = [
        {or: [[["held_on", ">", "9999-12-31"]], [["title", "==", "e"]]]},
      ];

      assert.deepEqual(titles({filter}), ["c", "e"]);
    });

    it("compares the date of the row a quantifier is about", () => {
      const filter = [
        {
          filter: [
            [{name: "held_on", outer: 1}, "<", {attribute: "starts_on"}],
          ],
          quantifier: "any",
          source: ["sessions"],
        },
      ];

      assert.deepEqual(titles({filter}), ["a", "b"]);
    });

    it("compares a related row's date inside a quantifier", () => {
      const filter = [
        {
          filter: [["starts_on", ">", "9999-12-31"]],
          quantifier: "any",
          source: ["sessions"],
        },
      ];

      assert.deepEqual(titles({filter}), ["a"]);
    });
  });

  // Mirrors the flat and disjunction cases of "triples/1" in
  // test/elixir/hologram/query/stage_test.exs. A quantifier's names stay as their own level writes
  // them here, where the server resolves them against the queried row.
  describe("triples()", () => {
    it("returns the predicates of a flat filter unchanged", () => {
      const filter = [
        ["a", "==", true],
        ["b", ">=", 3],
      ];

      assert.deepEqual(QueryKernel.triples(filter), filter);
    });

    it("walks nested disjunctions", () => {
      const filter = [
        {
          or: [
            [["a", "==", true], {or: [[["b", "==", 1]], [["b", "==", 2]]]}],
            [["c", "==", "x"]],
          ],
        },
      ];

      assert.deepEqual(QueryKernel.triples(filter), [
        ["a", "==", true],
        ["b", "==", 1],
        ["b", "==", 2],
        ["c", "==", "x"],
      ]);
    });

    it("walks the alternatives of a disjunction in order", () => {
      const filter = [
        {
          or: [
            [["a", "==", true]],
            [
              ["b", ">=", 3],
              ["c", "==", "x"],
            ],
          ],
        },
        ["d", "==", 1],
      ];

      assert.deepEqual(QueryKernel.triples(filter), [
        ["a", "==", true],
        ["b", ">=", 3],
        ["c", "==", "x"],
        ["d", "==", 1],
      ]);
    });

    it("walks a quantifier's filter, each name as its level writes it", () => {
      const filter = [
        {
          filter: [["body", "==", {attribute: {name: "name", outer: 1}}]],
          quantifier: "any",
          source: ["messages"],
        },
        ["name", "==", "general"],
      ];

      assert.deepStrictEqual(QueryKernel.triples(filter), [
        ["body", "==", {attribute: {name: "name", outer: 1}}],
        ["name", "==", "general"],
      ]);
    });
  });

  // The numbers that wait or that a page showed live beside the browser's rows, so these cases
  // have no twin in interpreter_test.exs.
  describe("run() - ordering by the numbers a save is given", () => {
    const TASK = "MyApp.Task";
    const SAVED_AT = "2026-11-24T10:00:00.000000Z";

    const row = (title, created, updated, extra = {}) =>
      Object.assign(
        {
          id: title,
          server_created_at: SAVED_AT,
          server_created_seq: created,
          server_updated_seq: updated,
          title,
        },
        extra,
      );

    const hold = (item) =>
      LocalDatabase.putRow(TASK, LocalDatabase.holdNumbers(TASK, item));

    const term = (overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity: TASK,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const titles = (overrides) =>
      QueryKernel.run(term(overrides)).map((node) => node.row.title);

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {
              id: "string",
              server_created_at: "utc_datetime_usec",
              server_created_seq: "integer",
              server_updated_seq: "integer",
              title: "string",
            },
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();

      LocalDatabase.raiseFinal(10);

      // final
      LocalDatabase.putRow(TASK, row("a", 3, 5));

      // shown by a page
      LocalDatabase.putRow(
        TASK,
        LocalDatabase.carryNumbers(TASK, row("b", 12, 14)),
      );

      // a stranger's, waiting
      hold(row("c", 11, 11));

      // this client's own, waiting
      hold(row("d", 16, 16, {$own: true}));
      hold(row("e", 15, 15, {$own: true}));

      // not saved yet
      LocalDatabase.putRow(
        TASK,
        row("f", null, null, {server_created_at: null}),
      );
    });

    it("orders the numbers that aren't final after the final ones", () => {
      assert.deepEqual(titles({sort: [["server_updated_seq", "asc"]]}), [
        "a",
        "b",
        "e",
        "d",
        "f",
      ]);
    });

    it("orders the numbers that aren't final first when descending", () => {
      assert.deepEqual(titles({sort: [["server_updated_seq", "desc"]]}), [
        "f",
        "d",
        "e",
        "b",
        "a",
      ]);
    });

    // The ids this client makes count up, so its rows the server hasn't saved go in the order it
    // made them, newest last when ascending and newest first when descending.
    it("orders the rows not saved yet by when they were made", () => {
      LocalDatabase.putRow(
        TASK,
        row("g", null, null, {server_created_at: null}),
      );

      assert.deepEqual(titles({sort: [["server_created_seq", "asc"]]}), [
        "a",
        "b",
        "e",
        "d",
        "f",
        "g",
      ]);

      assert.deepEqual(titles({sort: [["server_created_seq", "desc"]]}), [
        "g",
        "f",
        "d",
        "e",
        "b",
        "a",
      ]);
    });

    // Nothing tells where the stranger's row goes until its number is final, so it waits and the
    // rows the list shows keep their order.
    it("leaves out a row with no number known until it has one", () => {
      LocalDatabase.raiseFinal(11);

      assert.deepEqual(titles({sort: [["server_updated_seq", "asc"]]}), [
        "a",
        "c",
        "b",
        "e",
        "d",
        "f",
      ]);
    });

    it("leaves out a row with no number known by any of the sort's numbers", () => {
      LocalDatabase.putRow(TASK, row("g", 4, null));

      assert.deepEqual(
        titles({
          sort: [
            ["server_created_seq", "asc"],
            ["server_updated_seq", "asc"],
          ],
        }),
        ["a", "b", "e", "d", "f"],
      );
    });

    it("keeps a row with no number known in a list ordered by something else", () => {
      assert.deepEqual(titles({sort: [["title", "asc"]]}), [
        "a",
        "b",
        "c",
        "d",
        "e",
        "f",
      ]);
    });

    it("counts a row with no number known", () => {
      assert.equal(
        QueryKernel.run(
          term({cardinality: "count", sort: [["server_updated_seq", "asc"]]}),
        ),
        6,
      );
    });

    it("compares only a number final here or shown", () => {
      assert.deepEqual(titles({filter: [["server_updated_seq", ">", 4]]}), [
        "a",
        "b",
      ]);

      assert.deepEqual(titles({filter: [["server_updated_seq", "<", 20]]}), [
        "a",
        "b",
      ]);
    });

    it("compares only a number final here or shown on the operand's side", () => {
      const filter = [
        ["server_created_seq", "<=", {attribute: "server_updated_seq"}],
      ];

      assert.deepEqual(titles({filter}), ["a", "b"]);
    });

    it("judges an equality by the field as it reads", () => {
      assert.deepEqual(titles({filter: [["server_updated_seq", "==", null]]}), [
        "b",
        "c",
        "d",
        "e",
        "f",
      ]);

      assert.deepEqual(
        titles({filter: [["server_updated_seq", "==", 14]]}),
        [],
      );
    });

    it("compares the fields as they read without an entity type", () => {
      const shown = LocalDatabase.baseRow(TASK, "b");
      const filter = [["server_updated_seq", ">", 4]];

      assert.isTrue(QueryKernel.matches(shown, filter, TASK));
      assert.isFalse(QueryKernel.matches(shown, filter));
    });
  });
  // A server timestamp reads null only on a row the server hasn't confirmed, which goes at the
  // newest end, ordered among such rows by its id ahead of any later key, the way a number the
  // server hasn't given is - so a descending list shows the newest write first.
  describe("run() - ordering by the server's timestamps", () => {
    const TASK = "MyApp.Task";

    const term = (overrides = {}) =>
      Object.assign(
        {
          cardinality: "set",
          entity: TASK,
          filter: [],
          include: {},
          skip: null,
          sort: [["id", "asc"]],
          take: null,
        },
        overrides,
      );

    const titles = (sort) =>
      QueryKernel.run(term({sort})).map((node) => node.row.title);

    const put = (id, at) =>
      LocalDatabase.putRow(TASK, {
        id,
        server_created_at: at,
        server_updated_at: at,
        stamp: at,
        title: id,
      });

    beforeEach(() => {
      globalThis.Hologram.sync = {
        model: {
          [TASK]: {
            attributes: {
              id: "id",
              server_created_at: "datetime",
              server_updated_at: "datetime",
              stamp: "datetime",
              title: "string",
            },
            enumValues: {},
            relationships: {},
            serverOnly: [],
          },
        },
      };

      LocalDatabase.reset();
      Model.reset();

      // a year past 9999 orders after one before it only as an instant, not as characters
      put("a", "9999-01-01T00:00:00.000000Z");
      put("b", "10000-01-01T00:00:00.000000Z");
      put("c", null);
      put("d", null);
    });

    for (const name of ["server_created_at", "server_updated_at"]) {
      it(`puts an unconfirmed ${name} last when ascending`, () => {
        assert.deepEqual(
          titles([
            [name, "asc"],
            ["id", "asc"],
          ]),
          ["a", "b", "c", "d"],
        );
      });

      it(`puts an unconfirmed ${name} first when descending`, () => {
        assert.deepEqual(
          titles([
            [name, "desc"],
            ["id", "asc"],
          ]),
          ["d", "c", "b", "a"],
        );
      });
    }

    it("puts a missing value of another datetime at the end ascending and descending", () => {
      const sorted = (direction) =>
        titles([
          ["stamp", direction],
          ["id", "asc"],
        ]);

      assert.deepEqual(sorted("asc"), ["a", "b", "c", "d"]);
      assert.deepEqual(sorted("desc"), ["b", "a", "c", "d"]);
    });

    it("puts a missing value of a derived field named after a server timestamp last", () => {
      globalThis.Hologram.sync.model[TASK].attributes = {
        id: "id",
        stamp: "datetime",
        title: "string",
      };

      globalThis.Hologram.sync.model[TASK].derived = {
        server_created_at: {
          definition: {name: ["stamp"]},
          kind: "scalar",
          type: "datetime",
          values: null,
        },
      };

      Model.reset();

      assert.deepEqual(
        titles([
          ["server_created_at", "desc"],
          ["id", "asc"],
        ]),
        ["b", "a", "c", "d"],
      );
    });
  });
});
