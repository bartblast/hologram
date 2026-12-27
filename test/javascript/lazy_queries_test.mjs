"use strict";

import {
  assert,
  deepTermFixture,
  defineRuntimeGlobals,
  sinon,
} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Batches from "../../assets/js/batches.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Deltas from "../../assets/js/deltas.mjs";
import LazyQueries from "../../assets/js/lazy_queries.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Model from "../../assets/js/model.mjs";
import Overlay from "../../assets/js/overlay.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Tabs from "../../assets/js/tabs.mjs";
import Type from "../../assets/js/type.mjs";
import Utils from "../../assets/js/utils.mjs";

defineRuntimeGlobals();

describe("LazyQueries", () => {
  const PROJECT = "MyApp.Project";
  const TASK = "MyApp.Task";

  let clock, originalSync, posting;

  const ARGS = [Type.integer(1), Type.bitstring("abc")];
  const SPELLED_ARGS = JSON.parse(
    Serializer.serialize(Type.list(ARGS), "server"),
  );

  const query = (key, window = {}) => ({
    args: ARGS,
    cids: new Set([null]),
    field: "tasks",
    module: "MyApp.Board",
    term: {
      cardinality: "set",
      entity: key,
      filter: [],
      include: {},
      skip: null,
      sort: [],
      take: null,
      ...window,
    },
  });

  const shown = (...keys) => new Map(keys.map((key) => [key, query(key)]));

  // The first render of the next page, which shows the given queries.
  const showNextPage = (...keys) => {
    LazyQueries.pageLeft();
    LazyQueries.show(shown(...keys));
  };

  const subscribe = (key) => [
    "subscribe",
    key,
    "MyApp.Board",
    "tasks",
    SPELLED_ARGS,
  ];

  const settle = () => clock.tickAsync(0);

  const posted = () => posting.args.map(([_token, _numbers, ops]) => ops);

  // A pending batch numbered 7 moving the likes of the given tasks by 1, one write each.
  const pendingMoves = (...ids) => {
    const batch = new Batch(null);

    for (const id of ids) {
      batch.append({
        attribute_ops: {likes: {increment: 1}},
        entity_id: id,
        entity_type: TASK,
        op: "update",
        stamp: 1,
      });
    }

    batch.seal(7);
    Batches.pending = [batch];
    Overlay.push(batch);

    return batch;
  };

  const LIKES_MODEL = {
    [TASK]: {
      attributes: {id: "id", likes: "integer"},
      relationships: {},
      serverOnly: [],
    },
  };

  const putTasks = (count) => {
    for (let index = 0; index < count; index += 1) {
      LocalDatabase.putRow(TASK, {
        id: `t${index}`,
        server_created_seq: index,
      });
    }
  };

  beforeEach(() => {
    clock = sinon.useFakeTimers();

    originalSync = globalThis.Hologram.sync;
    globalThis.Hologram.sync = {lazyTypes: [TASK], model: {}};

    LazyQueries.reset();
    LocalDatabase.reset();

    posting = sinon.stub(Client, "sendSyncOps").resolves(204);
  });

  afterEach(() => {
    sinon.restore();
    clock.restore();

    LazyQueries.reset();
    LocalDatabase.reset();

    globalThis.Hologram.sync = originalSync;
  });

  describe("show()", () => {
    it("asks the session to open a query shown, once", async () => {
      LazyQueries.started("token_1");

      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown("a"));
      await settle();

      sinon.assert.calledOnceWithExactly(
        posting,
        "token_1",
        {number: 1, replaces: []},
        [subscribe("a")],
      );
    });

    it("asks the session to close a query the next page doesn't show, and forgets its answer", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a", "b"));
      await settle();

      LocalDatabase.readyQuery("a", [], null);
      LocalDatabase.putLiveCount("a", 3);

      showNextPage("b");
      await settle();

      assert.deepStrictEqual(posted()[1], [["release", "a"]]);
      assert.isNull(LocalDatabase.queryState("a"));
      assert.isNull(LocalDatabase.liveCount("a"));
    });

    it("asks again for a query that was closed and came back while a POST was out", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown("a", "b"));
      showNextPage("b");
      LazyQueries.show(shown("a", "b"));
      await settle();

      assert.deepStrictEqual(posted().slice(1), [
        [subscribe("b")],
        [subscribe("a")],
      ]);
    });

    it("sends releases too long for one POST in several", async () => {
      const longKey = (letter) => letter.repeat(LazyQueries.MAX_LENGTH / 2 + 1);

      LazyQueries.started("token_1");
      LazyQueries.show(shown(longKey("a"), longKey("b")));
      await settle();

      showNextPage();
      await settle();

      assert.deepStrictEqual(posted().slice(2), [
        [["release", longKey("a")]],
        [["release", longKey("b")]],
      ]);
    });

    it("asks nothing for a query that came and went while a POST was out", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      LazyQueries.show(shown("a", "b"));
      showNextPage("a");
      await settle();

      assert.deepStrictEqual(posted(), [[subscribe("a")]]);
    });

    it("asks nothing while no session serves the tab", async () => {
      LazyQueries.show(shown("a"));
      await settle();

      sinon.assert.notCalled(posting);
    });

    // Back shows the page the answers its snapshot saved, and none that was let go of as ready.
    it("forgets a carried answer of a left page while no session serves the tab", () => {
      LocalDatabase.carryQueries({a: ["t1"]});

      LazyQueries.show(shown("a"));
      showNextPage();

      assert.isNull(LocalDatabase.queryState("a"));
    });

    it("forgets a carried count of a left page while no session serves the tab", () => {
      LocalDatabase.syncCounts = {"MyApp.Board/total/a": 3};

      LazyQueries.show(shown("a"));
      showNextPage();

      assert.deepStrictEqual(LocalDatabase.syncCounts, {});
    });

    it("forgets a live count of a left page while no session serves the tab", () => {
      LocalDatabase.carryQueries({a: null});

      LazyQueries.show(shown("a"));
      LocalDatabase.putLiveCount("a", 5);
      showNextPage();

      assert.isNull(LocalDatabase.liveCount("a"));
    });

    it("forgets an answer a page carried that its render doesn't show", async () => {
      LazyQueries.started("token_1");
      LocalDatabase.carryQueries({a: ["t1"], b: ["t2"]});
      LazyQueries.pageCarried(["a", "b"]);

      LazyQueries.show(shown("b"));

      assert.isNull(LocalDatabase.queryState("a"));
      assert.equal(LocalDatabase.queryState("b"), "carried");
    });

    it("forgets an answer a page carried that its render doesn't show while no session serves the tab", () => {
      LocalDatabase.carryQueries({a: ["t1"]});
      LazyQueries.pageCarried(["a"]);

      LazyQueries.show(shown());

      assert.isNull(LocalDatabase.queryState("a"));
    });

    it("forgets a ready answer of a left page while no session serves the tab", () => {
      LazyQueries.show(shown("a"));
      LocalDatabase.readyQuery("a", [], null);

      showNextPage();

      assert.isNull(LocalDatabase.queryState("a"));
    });

    it("leaves out a query whose arguments can't be sent", async () => {
      const logging = sinon.stub(console, "error");
      const failing = sinon.stub(Serializer, "serialize").throws(new Error());

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      failing.restore();
      LazyQueries.show(shown("a", "b"));
      await settle();

      sinon.assert.calledOnce(logging);
      assert.deepStrictEqual(posted(), [[subscribe("b")]]);
    });

    it("leaves out a query longer than one may be, and tells so once", async () => {
      const logging = sinon.stub(console, "error");
      const longKey = "a".repeat(LazyQueries.MAX_QUERY_LENGTH);

      LazyQueries.started("token_1");
      LazyQueries.show(shown(longKey, "b"));
      await settle();

      showNextPage("b");
      await settle();

      showNextPage(longKey, "b");
      await settle();

      sinon.assert.calledOnceWithExactly(
        logging,
        "Hologram: the server can't answer the derived field tasks in MyApp.Board, because its arguments are too big to send",
      );

      assert.deepStrictEqual(posted()[0], [subscribe("b")]);
      assert.isFalse(
        posted()
          .flat()
          .some(([_op, key]) => key === longKey),
      );
    });

    it("sends subscribes too long for one POST in several", async () => {
      LazyQueries.started("token_1");

      const longKey = (letter) => letter.repeat(LazyQueries.MAX_LENGTH / 2 + 1);

      LazyQueries.show(shown(longKey("a"), longKey("b")));
      await settle();

      assert.deepStrictEqual(posted(), [
        [subscribe(longKey("a"))],
        [subscribe(longKey("b"))],
      ]);
    });

    it("presents with no number the rows of a page from before a rebuild", async () => {
      const place = "12.7.1700000000000000.digest-1.p0.t0.2";

      for (const id of ["t1", "t2"]) {
        LocalDatabase.putRow(TASK, {id, server_created_seq: 7});
        LocalDatabase.markCarried(TASK, id);
      }

      LocalDatabase.noteCarriedPoint("100", "digest-1", 1);

      LocalDatabase.restore(
        [
          {
            facts: {},
            id: "t2",
            row: {id: "t2", server_created_seq: 7},
            type: TASK,
          },
        ],
        null,
        place,
        true,
        "digest-1",
      );

      LazyQueries.pageCarried([]);
      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await settle();

      assert.deepStrictEqual(posted()[0][0], [
        "hold",
        {
          [TASK]: [
            ["t1", null],
            ["t2", "7"],
          ],
        },
      ]);
    });

    it("presents the rows a page carried, ahead of the queries its render shows", async () => {
      LazyQueries.started("token_1");

      LocalDatabase.putRow(TASK, {id: "t1", server_created_seq: 7});
      LocalDatabase.markCarried(TASK, "t1");
      LazyQueries.pageCarried([]);

      LazyQueries.show(shown("a"));
      await settle();

      assert.deepStrictEqual(posted(), [
        [["hold", {[TASK]: [["t1", "7"]]}], subscribe("a")],
      ]);
    });

    it("presents the rows a page carried, though its render shows no new query", async () => {
      LazyQueries.started("token_1");

      LocalDatabase.putRow(TASK, {id: "t1", server_created_seq: 7});
      LocalDatabase.markCarried(TASK, "t1");
      LazyQueries.pageCarried([]);

      LazyQueries.show(shown());
      await settle();

      assert.deepStrictEqual(posted(), [[["hold", {[TASK]: [["t1", "7"]]}]]]);
    });

    it("presents no row carried of a type that isn't lazy, or gone since", async () => {
      LazyQueries.started("token_1");

      LocalDatabase.putRow(PROJECT, {id: "p1"});
      LocalDatabase.markCarried(PROJECT, "p1");
      LocalDatabase.markCarried(TASK, "t1");
      LazyQueries.pageCarried([]);

      LazyQueries.show(shown());
      await settle();

      sinon.assert.notCalled(posting);
    });
  });

  describe("a query the page no longer shows", () => {
    const KEYS = Array.from(
      {length: LazyQueries.RECENT_LIMIT + 2},
      (_item, index) => `key_${index}`,
    );

    const answer = (key) => {
      LazyQueries.answered(key);
      LocalDatabase.readyQuery(key, [], null);
    };

    const showEach = (keys) => {
      for (const key of keys) {
        LazyQueries.show(shown(key));
        answer(key);
      }
    };

    beforeEach(async () => {
      LazyQueries.started("token_1");
      await settle();
    });

    it("stays open with its answer, and is asked nothing more when it is shown again", async () => {
      showEach(["a", "b"]);
      await settle();

      LazyQueries.show(shown("a"));
      await settle();

      assert.deepStrictEqual(posted(), [[subscribe("a")], [subscribe("b")]]);
      assert.equal(LocalDatabase.queryState("a"), "ready");
      assert.equal(LocalDatabase.queryState("b"), "ready");
    });

    it("keeps its live count", () => {
      LazyQueries.show(shown("a"));
      LazyQueries.answered("a");
      LocalDatabase.putLiveCount("a", 3);
      LazyQueries.show(shown("b"));

      assert.equal(LocalDatabase.liveCount("a"), 3);
    });

    it("stays open with the answer a page carried", () => {
      LocalDatabase.carryQueries({a: ["t1"]});

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown("b"));

      assert.isTrue(LazyQueries.isOpen("a"));
      assert.isFalse(LazyQueries.isShown("a"));
    });

    it("isn't kept open when it wasn't answered", async () => {
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown("b"));
      await settle();

      assert.isFalse(LazyQueries.isOpen("a"));
      assert.deepStrictEqual(posted()[1], [["release", "a"], subscribe("b")]);
    });

    it("is closed once the limit of later ones left the screen", async () => {
      showEach(KEYS.slice(0, -1));
      await settle();

      assert.isTrue(LazyQueries.isOpen(KEYS[0]));

      showEach(KEYS.slice(-1));
      await settle();

      assert.deepStrictEqual(
        KEYS.filter((key) => !LazyQueries.isOpen(key)),
        [KEYS[0]],
      );

      assert.deepStrictEqual(posted().at(-1), [
        ["release", KEYS[0]],
        subscribe(KEYS.at(-1)),
      ]);

      assert.isNull(LocalDatabase.queryState(KEYS[0]));
    });

    it("is closed by when it was last shown", () => {
      showEach(KEYS.slice(0, -1));
      showEach([KEYS[0]]);
      showEach([KEYS.at(-1)]);

      assert.deepStrictEqual(
        KEYS.filter((key) => !LazyQueries.isOpen(key)),
        [KEYS[1]],
      );
    });

    describe("over the limit", () => {
      const LIST_CID = Type.bitstring("list");
      const ROW_CID = Type.bitstring("row");

      const showBy = (cids, ...keys) => {
        LazyQueries.show(
          new Map(
            keys.map((key) => [key, {...query(key), cids: new Set(cids)}]),
          ),
        );

        keys.forEach(answer);
      };

      const closed = (keys) => keys.filter((key) => !LazyQueries.isOpen(key));

      beforeEach(() => {
        sinon
          .stub(ComponentRegistry, "isDerivedCurrent")
          .callsFake((cid) => cid === LIST_CID);
      });

      it("is closed before one shown longer ago whose component is still on the page", () => {
        showBy([LIST_CID], "list");
        showBy([ROW_CID], ...KEYS);
        showBy([LIST_CID], "other_list");

        assert.deepStrictEqual(closed(["list", ...KEYS]), KEYS.slice(0, 3));
      });

      it("counts as its component's while one of those that showed it is on the page", () => {
        showBy([ROW_CID, LIST_CID], "list");
        showBy([ROW_CID], ...KEYS);
        showBy([LIST_CID], "other_list");

        assert.isTrue(LazyQueries.isOpen("list"));
      });

      it("counts as left by its component when it was shown by one with no cid", () => {
        showBy([null], "list");
        showBy([LIST_CID], ...KEYS.slice(0, LazyQueries.RECENT_LIMIT));
        showBy([LIST_CID], "other_list");

        assert.deepStrictEqual(closed(["list", ...KEYS.slice(0, -2)]), [
          "list",
        ]);
      });

      it("goes by the components that showed it last", () => {
        showBy([LIST_CID], "list");
        showBy([ROW_CID], "list");
        showBy([ROW_CID], ...KEYS.slice(0, LazyQueries.RECENT_LIMIT));
        showBy([LIST_CID], "other_list");

        assert.isFalse(LazyQueries.isOpen("list"));
      });

      it("is closed when the components of all are on the page, shown the longest ago", () => {
        showBy([LIST_CID], ...KEYS);
        showBy([LIST_CID], "other_list");

        assert.deepStrictEqual(closed(KEYS), KEYS.slice(0, 2));
      });
    });

    it("is closed by a page mount, unless the new page shows it", async () => {
      showEach(["a", "b", "c"]);
      await settle();

      showNextPage("a");
      await settle();

      assert.deepStrictEqual(posted().at(-1), [
        ["release", "b"],
        ["release", "c"],
      ]);

      assert.equal(LocalDatabase.queryState("a"), "ready");
      assert.isNull(LocalDatabase.queryState("b"));
      assert.isNull(LocalDatabase.queryState("c"));

      // The new page keeps its own.
      LazyQueries.show(shown("d"));

      assert.isTrue(LazyQueries.isOpen("a"));
    });

    it("stays open while another tab shows it", async () => {
      LazyQueries.show(shown("a"));

      LazyQueries.takeTab(
        "tab_2",
        [["a", {args: [1], field: "tasks", module: "MyApp.Board", size: 0}]],
        [],
      );

      answer("a");
      showNextPage();
      await settle();

      assert.deepStrictEqual(posted(), [[subscribe("a")]]);
      assert.equal(LocalDatabase.queryState("a"), "ready");
    });

    it("is asked for again when a session starts", async () => {
      showEach(["a", "b"]);
      await settle();

      LazyQueries.started("token_2");
      await settle();

      assert.deepStrictEqual(posted().at(-1), [subscribe("b"), subscribe("a")]);
      assert.equal(LocalDatabase.queryState("a"), "ready");
    });

    it("keeps its answer while no session serves the tab", () => {
      showEach(["a"]);
      LazyQueries.disconnected();
      LazyQueries.show(shown("b"));

      assert.equal(LocalDatabase.queryState("a"), "ready");
    });

    it("isn't kept open when the session refused it", async () => {
      LazyQueries.show(shown("a"));
      await settle();
      answer("a");

      const ways = [LazyQueries.askedAs("a")];

      LazyQueries.refused("a", "stale", ways);
      LocalDatabase.staleQuery("a");

      assert.deepStrictEqual(LazyQueries.refusedWays("a"), ways);

      LazyQueries.show(shown("b"));

      assert.isFalse(LazyQueries.isOpen("a"));
      assert.isNull(LocalDatabase.queryState("a"));
    });

    it("isn't kept open when its arguments can't be sent", () => {
      sinon.stub(console, "error");
      sinon.stub(Serializer, "serialize").throws(new Error());

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown("b"));

      assert.isFalse(LazyQueries.isOpen("a"));
    });

    describe("with a longer window of it on screen", () => {
      const showWindow = (key, window) =>
        LazyQueries.show(new Map([[key, query(TASK, window)]]));

      beforeEach(() => {
        showWindow("take_20", {take: 20});
        answer("take_20");
      });

      for (const take of [40, 40n, null]) {
        it(`is closed as soon as that one is ready (take ${take})`, async () => {
          showWindow("longer", {take});
          assert.isTrue(LazyQueries.isOpen("take_20"));
          await settle();

          answer("longer");
          await settle();

          assert.isFalse(LazyQueries.isOpen("take_20"));
          assert.isNull(LocalDatabase.queryState("take_20"));
          assert.deepStrictEqual(posted().at(-1), [["release", "take_20"]]);
        });
      }

      it("stays open once the page was left, until the next page's render", () => {
        showWindow("longer", {take: 40});
        LazyQueries.pageLeft();

        answer("longer");

        assert.isTrue(LazyQueries.isOpen("take_20"));
        assert.equal(LocalDatabase.queryState("take_20"), "ready");

        showNextPage("take_20");

        assert.equal(LocalDatabase.queryState("take_20"), "ready");
      });

      it("is closed at once when that one is ready already", () => {
        showWindow("take_40", {take: 40});
        showWindow("take_20", {take: 20});
        answer("take_40");

        showWindow("take_40", {take: 40});

        assert.isFalse(LazyQueries.isOpen("take_20"));
      });

      it("stays open when that one is of another query, or not longer", () => {
        for (const [key, window] of [
          ["shorter", {take: 10}],
          ["skipping", {skip: 5, take: 40}],
          ["sorted", {sort: [["title", "asc"]], take: 40}],
          ["one", {cardinality: "one"}],
        ]) {
          showWindow(key, window);
          answer(key);

          assert.isTrue(LazyQueries.isOpen("take_20"), key);
        }
      });
    });
  });

  describe("closeRecent()", () => {
    beforeEach(() => {
      LocalDatabase.readyQuery("a", [], null);
    });

    it("closes the queries the page no longer shows", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a", "b"));
      LazyQueries.show(shown("b"));
      await settle();

      LazyQueries.closeRecent();
      await settle();

      assert.deepStrictEqual(posted()[1], [["release", "a"]]);
      assert.isTrue(LazyQueries.isOpen("b"));
    });

    it("closes none once the page was left, until the next page's render", () => {
      LazyQueries.show(shown("a", "b"));
      LazyQueries.show(shown("b"));

      LazyQueries.pageLeft();
      LazyQueries.closeRecent();

      assert.isTrue(LazyQueries.isOpen("a"));

      LazyQueries.show(shown("b"));

      assert.isFalse(LazyQueries.isOpen("a"));
    });
  });

  describe("recentTerms()", () => {
    it("gives the terms of the queries the page no longer shows", () => {
      const queries = shown("a", "b");

      LocalDatabase.readyQuery("a", [], null);
      LazyQueries.show(queries);
      LazyQueries.show(shown("b"));

      assert.deepStrictEqual(LazyQueries.recentTerms(), [
        ["a", queries.get("a").term],
      ]);
    });
  });

  describe("started()", () => {
    it("presents every lazy row held and opens every query on screen", async () => {
      LocalDatabase.putRow(PROJECT, {id: "p1", server_created_seq: 1});
      putTasks(2);

      LazyQueries.show(shown("a", "b"));
      LazyQueries.started("token_1");
      await settle();

      sinon.assert.calledOnceWithExactly(
        posting,
        "token_1",
        {number: 1, replaces: []},
        [
          [
            "hold",
            {
              [TASK]: [
                ["t0", "0"],
                ["t1", "1"],
              ],
            },
          ],
          subscribe("a"),
          subscribe("b"),
        ],
      );
    });

    it("leaves an answer a page carried, before its render", () => {
      LocalDatabase.carryQueries({a: ["t1"]});
      LazyQueries.pageCarried(["a"]);

      LazyQueries.started("token_1");

      assert.equal(LocalDatabase.queryState("a"), "carried");
    });

    it("asks a new session for everything again", async () => {
      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await settle();

      LazyQueries.started("token_2");
      await settle();

      assert.deepStrictEqual(posting.args, [
        ["token_1", {number: 1, replaces: []}, [subscribe("a")]],
        ["token_2", {number: 2, replaces: []}, [subscribe("a")]],
      ]);
    });

    it("doesn't wait for the POST made to the session before", async () => {
      let answer;
      posting.onFirstCall().returns(
        new Promise((resolve) => {
          answer = resolve;
        }),
      );

      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      LazyQueries.started("token_2");
      await settle();

      const tokens = () => posting.args.map(([token]) => token);

      assert.deepStrictEqual(tokens(), ["token_1", "token_2"]);

      answer(null);
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(tokens(), ["token_1", "token_2"]);
    });

    it("sends a page of rows once the one before it was answered, and the queries with the first", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);

      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await settle();

      assert.equal(posting.callCount, 1);

      assert.deepStrictEqual(posted()[0], [
        [
          "hold",
          {
            [TASK]: Array.from({length: LazyQueries.PAGE_SIZE}, (_, index) => [
              `t${index}`,
              String(index),
            ]),
          },
        ],
        subscribe("a"),
      ]);

      LazyQueries.held({});
      await settle();

      assert.equal(posting.callCount, 2);
      assert.deepStrictEqual(posted()[1], [
        [
          "hold",
          {
            [TASK]: [
              [`t${LazyQueries.PAGE_SIZE}`, String(LazyQueries.PAGE_SIZE)],
            ],
          },
        ],
      ]);
    });

    it("takes an answer that comes before its POST's reply", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);

      LazyQueries.started("token_1");
      LazyQueries.held({});
      await settle();

      assert.equal(posting.callCount, 2);
    });

    it("presents the rows the queries on screen answered with first", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);
      LocalDatabase.carryQueries({a: [`t${LazyQueries.PAGE_SIZE}`]});

      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await settle();

      assert.equal(posted()[0][0][1][TASK][0][0], `t${LazyQueries.PAGE_SIZE}`);
    });

    it("leaves out the rows gone by the time their page goes out", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);

      LazyQueries.started("token_1");
      await settle();

      LocalDatabase.deleteRow(TASK, `t${LazyQueries.PAGE_SIZE}`);
      LazyQueries.held({});
      await settle();

      assert.equal(posting.callCount, 1);
    });

    it("presents the rows a page carried when the rows queued before them are gone", async () => {
      const last = `t${LazyQueries.PAGE_SIZE}`;

      putTasks(LazyQueries.PAGE_SIZE + 1);

      LazyQueries.started("token_1");
      await settle();

      LocalDatabase.putRow(TASK, {id: "t_new", server_created_seq: 7});
      LocalDatabase.markCarried(TASK, "t_new");
      LazyQueries.pageCarried([]);
      LazyQueries.show(shown());

      LocalDatabase.deleteRow(TASK, last);
      LazyQueries.held({});
      await settle();

      assert.deepStrictEqual(posted()[1], [
        ["hold", {[TASK]: [["t_new", "7"]]}],
      ]);
    });
  });

  describe("groupSession()", () => {
    it("leaves the numbers of POSTs going on", async () => {
      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await settle();

      LazyQueries.groupSession(true);
      LazyQueries.show(shown("a", "b"));
      await settle();

      LazyQueries.started("token_2");
      await settle();

      assert.deepStrictEqual(
        posting.args.map(([token, {number}]) => [token, number]),
        [
          ["token_1", 1],
          ["token_1", 2],
          ["token_2", 3],
        ],
      );
    });
  });

  describe("presentCarried()", () => {
    it("presents the carried rows with the next render", async () => {
      LazyQueries.started("token_1");
      await settle();

      putTasks(2);
      LocalDatabase.markCarried(TASK, "t1");
      LazyQueries.presentCarried();
      await settle();

      sinon.assert.notCalled(posting);

      LazyQueries.show(shown());
      await settle();

      assert.deepStrictEqual(posted(), [[["hold", {[TASK]: [["t1", "1"]]}]]]);
    });
  });

  describe("presentAll()", () => {
    it("presents the rows kept from before a refill with no number", async () => {
      putTasks(1);

      LazyQueries.started("token_1");
      await settle();
      LazyQueries.held({});

      LocalDatabase.beginRefill();
      LazyQueries.presentAll();
      await settle();

      assert.deepStrictEqual(posted(), [
        [["hold", {[TASK]: [["t0", "0"]]}]],
        [["hold", {[TASK]: [["t0", null]]}]],
      ]);
    });

    it("presents nothing while no session serves the tab", async () => {
      putTasks(1);

      LazyQueries.presentAll();
      await settle();

      sinon.assert.notCalled(posting);
    });
  });

  describe("disconnected()", () => {
    it("asks nothing of the session the tab had", async () => {
      LazyQueries.started("token_1");
      LazyQueries.disconnected();

      LazyQueries.show(shown("a"));
      await settle();

      sinon.assert.notCalled(posting);
    });

    it("makes no POST again", async () => {
      posting.resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.disconnected();
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      sinon.assert.calledOnce(posting);
    });
  });

  describe("a POST that failed", () => {
    for (const status of [null, 404, 408, 429, 503]) {
      it(`is made again after a while (${status})`, async () => {
        putTasks(1);
        posting.onFirstCall().resolves(status);

        LazyQueries.show(shown("a"));
        LazyQueries.started("token_1");
        await settle();

        await clock.tickAsync(LazyQueries.RETRY_DELAY_MS - 1);
        sinon.assert.calledOnce(posting);

        await clock.tickAsync(1);
        sinon.assert.calledTwice(posting);
        assert.deepStrictEqual(posted()[1], posted()[0]);
      });
    }

    const numbers = () =>
      posting.args.map(([_token, {number, replaces}]) => [number, replaces]);

    it("is named by the ones made in its place until the session takes one", async () => {
      posting.onFirstCall().resolves(null);
      posting.onSecondCall().resolves(503);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS * 2);

      LazyQueries.show(shown("a", "b"));
      await settle();

      assert.deepStrictEqual(numbers(), [
        [1, []],
        [2, [1]],
        [3, [1, 2]],
        [4, []],
      ]);

      assert.deepStrictEqual(posted(), [
        [subscribe("a")],
        [subscribe("a")],
        [subscribe("a")],
        [subscribe("b")],
      ]);
    });

    it("is named again after the server refused the one made in its place", async () => {
      posting.onFirstCall().resolves(null);
      posting.onSecondCall().resolves(403);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      LazyQueries.show(shown("a", "b"));
      await settle();

      assert.deepStrictEqual(numbers(), [
        [1, []],
        [2, [1]],
        [3, [1]],
      ]);
    });

    it("isn't named when the server refused it", async () => {
      posting.onFirstCall().resolves(403);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown("a", "b"));
      await settle();

      assert.deepStrictEqual(numbers(), [
        [1, []],
        [2, []],
      ]);
    });

    it("is named with the last ones that failed, up to a limit", async () => {
      posting.resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));

      await clock.tickAsync(
        LazyQueries.RETRY_DELAY_MS * (LazyQueries.MAX_REPLACED + 1),
      );

      const [number, replaces] = numbers().at(-1);

      assert.equal(number, LazyQueries.MAX_REPLACED + 2);
      assert.equal(replaces.length, LazyQueries.MAX_REPLACED);
      assert.equal(replaces[0], 2);
      assert.equal(replaces.at(-1), LazyQueries.MAX_REPLACED + 1);
    });

    it("isn't named to the next session, whose numbers go on", async () => {
      posting.onFirstCall().resolves(null);
      posting.onSecondCall().resolves(null);

      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      LazyQueries.started("token_2");
      await settle();

      assert.deepStrictEqual(
        posting.args.map(([token, {number, replaces}]) => [
          token,
          number,
          replaces,
        ]),
        [
          ["token_1", 1, []],
          ["token_1", 2, [1]],
          ["token_2", 3, []],
        ],
      );
    });

    it("holds what is asked meanwhile until then", async () => {
      posting.onFirstCall().resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown("a", "b"));
      await settle();
      sinon.assert.calledOnce(posting);

      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);
      assert.deepStrictEqual(posted()[1], [subscribe("a"), subscribe("b")]);
    });

    it("closes a query it may have opened that was closed meanwhile", async () => {
      posting.onFirstCall().resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      showNextPage();
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(posted()[1], [["release", "a"]]);
    });

    it("opens a query it may have closed that came back meanwhile", async () => {
      posting.onSecondCall().resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      showNextPage();
      LazyQueries.show(shown("a"));
      await settle();
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(posted()[2], [subscribe("a")]);
    });

    it("presents again only the rows the session didn't answer about meanwhile", async () => {
      let fail;

      putTasks(LazyQueries.PAGE_SIZE + 1);

      posting.onFirstCall().returns(
        new Promise((resolve) => {
          fail = resolve;
        }),
      );

      LazyQueries.started("token_1");
      await settle();

      const [first, second, ...others] = Object.keys(
        LocalDatabase.baseTable(TASK),
      ).slice(0, LazyQueries.PAGE_SIZE);

      LazyQueries.held({[TASK]: others});
      fail(null);
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(
        posted()[1][0][1][TASK].map(([id]) => id),
        [first, second],
      );
    });

    it("presents the next page when the session answered about the whole one", async () => {
      let fail;

      putTasks(LazyQueries.PAGE_SIZE + 1);

      posting.onFirstCall().returns(
        new Promise((resolve) => {
          fail = resolve;
        }),
      );

      LazyQueries.started("token_1");
      await settle();

      LazyQueries.held({
        [TASK]: Object.keys(LocalDatabase.baseTable(TASK)).slice(
          0,
          LazyQueries.PAGE_SIZE,
        ),
      });
      fail(null);
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(
        posted()[1][0][1][TASK].map(([id]) => id),
        [`t${LazyQueries.PAGE_SIZE}`],
      );
    });

    it("isn't made again when the server refused it", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);
      posting.onFirstCall().resolves(400);

      LazyQueries.started("token_1");
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      // The next page doesn't wait for an answer that never comes.
      assert.equal(posting.callCount, 2);
      assert.equal(posted()[1][0][1][TASK][0][0], `t${LazyQueries.PAGE_SIZE}`);

      // Nor does the refused one come back once that page is answered.
      LazyQueries.held({});
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.equal(posting.callCount, 2);
    });

    it("lets a query too long to go with it go out once the server refused it", async () => {
      const key = "a".repeat(LazyQueries.MAX_LENGTH + 1);
      const hold = ["hold", {[TASK]: [["t0", "0"]]}];

      putTasks(1);
      LocalDatabase.markCarried(TASK, "t0");

      posting.onFirstCall().resolves(403);
      posting.onSecondCall().resolves(403);

      LazyQueries.started("token_1");
      LazyQueries.show(shown(key));
      await settle();

      assert.deepStrictEqual(posted(), [[hold], [subscribe(key)]]);

      // The next session is presented the rows.
      LazyQueries.started("token_2");
      await settle();

      assert.deepStrictEqual(posted().slice(2), [[hold], [subscribe(key)]]);
    });

    it("goes out again after the server refused it once more rows were carried", async () => {
      putTasks(1);
      LocalDatabase.markCarried(TASK, "t0");
      posting.onFirstCall().resolves(403);

      LazyQueries.started("token_1");
      await settle();

      LazyQueries.pageCarried([]);
      LazyQueries.show(shown("a"));
      await settle();

      assert.deepStrictEqual(posted().at(-1), [
        ["hold", {[TASK]: [["t0", "0"]]}],
        subscribe("a"),
      ]);
    });
  });

  describe("a POST too big for the server", () => {
    it("isn't made again, and tells so of its query", async () => {
      const logging = sinon.stub(console, "error");
      posting.resolves(413);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      sinon.assert.calledOnce(posting);

      sinon.assert.calledOnceWithExactly(
        logging,
        "Hologram: the server can't answer the derived field tasks in MyApp.Board, because its arguments are too big to send",
      );
    });

    it("tells so of every field it asked for", async () => {
      const logging = sinon.stub(console, "error");
      posting.resolves(413);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a").set("b", {...query("b"), field: "done"}));
      await settle();

      sinon.assert.calledOnce(posting);
      sinon.assert.calledTwice(logging);

      assert.include(logging.firstCall.args[0], "field tasks in MyApp.Board");
      assert.include(logging.secondCall.args[0], "field done in MyApp.Board");
    });

    it("tells so once per field, whichever of its queries is refused", async () => {
      const logging = sinon.stub(console, "error");
      posting.resolves(413);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.started("token_2");
      LazyQueries.show(shown("a", "b"));
      await settle();

      sinon.assert.calledThrice(posting);
      sinon.assert.calledOnce(logging);
    });

    it("tells nothing of the query of one refused for something else", async () => {
      const logging = sinon.stub(console, "error");
      posting.resolves(400);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      sinon.assert.notCalled(logging);
    });
  });

  describe("refused()", () => {
    it("asks again for a query over the limit once another was closed", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a", "b"));
      await settle();

      LazyQueries.refused("b", "limit");
      LazyQueries.show(shown("a", "b"));
      await settle();
      sinon.assert.calledOnce(posting);

      showNextPage("b");
      await settle();

      assert.deepStrictEqual(posted().slice(1), [
        [["release", "a"]],
        [subscribe("b")],
      ]);
    });

    it("asks again for a query over the limit whose refusal came after another was closed", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a", "b"));
      await settle();

      showNextPage("b");
      await settle();

      LazyQueries.refused("b", "limit");
      await settle();

      assert.deepStrictEqual(posted().slice(1), [
        [["release", "a"]],
        [subscribe("b")],
      ]);

      // Nothing was closed since it was asked again.
      LazyQueries.refused("b", "limit");
      await settle();

      sinon.assert.calledThrice(posting);
    });

    it("doesn't ask again for a query refused for another reason", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a", "b"));
      await settle();

      LazyQueries.refused("b", "stale", [LazyQueries.askedAs("b")]);
      showNextPage("b");
      await settle();

      assert.deepStrictEqual(posted().slice(1), [[["release", "a"]]]);
    });
  });

  // Tabs of different builds can ask one query in different ways.
  describe("a query asked in several ways", () => {
    const THEIRS = {args: [1], field: "cards", module: "MyApp.Old", size: 0};
    const THEIR_SUBSCRIBE = ["subscribe", "a", "MyApp.Old", "cards", [1]];

    beforeEach(async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      LazyQueries.takeTab("tab_2", [["a", THEIRS]], []);
      await settle();
    });

    it("is asked in the next way once one was refused", async () => {
      const isFinal = LazyQueries.refused("a", "stale", [
        LazyQueries.askedAs("a"),
      ]);
      await settle();

      assert.isFalse(isFinal);
      assert.deepStrictEqual(posted(), [[subscribe("a")], [THEIR_SUBSCRIBE]]);
    });

    it("is refused once every way was", async () => {
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      const isFinal = LazyQueries.refused("a", "stale", [
        LazyQueries.askedAs("a"),
      ]);
      await settle();

      assert.isTrue(isFinal);
      sinon.assert.calledTwice(posting);
    });

    it("is asked in a way that came once every other was refused", async () => {
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.takeTab(
        "tab_3",
        [["a", {...THEIRS, module: "MyApp.New"}]],
        [],
      );
      await settle();

      assert.deepStrictEqual(posted()[2], [
        ["subscribe", "a", "MyApp.New", "cards", [1]],
      ]);
    });

    it("is asked again in the way it was refused in once a tab shows it anew", async () => {
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.takeTab("tab_3", [["a", THEIRS]], []);
      await settle();

      assert.deepStrictEqual(posted()[2], [THEIR_SUBSCRIBE]);
    });

    it("is asked again in another way once a tab that shows it changed to it", async () => {
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.takeTab("tab_2", [["a", {...THEIRS, field: "my_cards"}]], []);
      await settle();

      assert.deepStrictEqual(posted()[2], [
        ["subscribe", "a", "MyApp.Old", "my_cards", [1]],
      ]);
    });

    it("is asked in the way of another field once that shows it", async () => {
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      LazyQueries.show(new Map([["a", {...query("a"), field: "my_tasks"}]]));
      await settle();

      assert.deepStrictEqual(posted()[2], [
        ["subscribe", "a", "MyApp.Board", "my_tasks", SPELLED_ARGS],
      ]);
    });

    it("is refused again once the tab whose way was left to try went", async () => {
      // The refusal comes while a POST is out, so the next way isn't asked yet.
      let reply;
      posting.returns(new Promise((resolve) => (reply = resolve)));

      LazyQueries.show(shown("a", "b"));
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      LazyQueries.tabGone("tab_2");

      posting.resolves(204);
      reply(204);
      await settle();

      assert.deepStrictEqual(posted().slice(1), [
        [subscribe("b")],
        [subscribe("a")],
      ]);

      assert.isTrue(
        LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]),
      );
    });

    it("isn't asked in a refused way again by a render before its next way was asked", async () => {
      // The refusal comes while a POST is out, so the next way isn't asked yet.
      let reply;
      posting.returns(new Promise((resolve) => (reply = resolve)));

      LazyQueries.show(shown("a", "b"));
      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      LazyQueries.show(shown("a", "b"));

      posting.resolves(204);
      reply(204);
      await settle();

      assert.deepStrictEqual(posted().slice(1), [
        [subscribe("b")],
        [THEIR_SUBSCRIBE],
      ]);
    });

    it("answers the ways refused once none is left", async () => {
      const ways = [LazyQueries.askedAs("a"), '["MyApp.Old","cards",[1]]'];

      LazyQueries.refused("a", "stale", [ways[0]]);
      assert.isNull(LazyQueries.refusedWays("a"));

      LazyQueries.refused("a", "stale", [ways[1]]);
      assert.deepStrictEqual(LazyQueries.refusedWays("a"), ways);
    });

    it("is asked in the way of the tab that still shows it", async () => {
      LazyQueries.disconnected();
      showNextPage();
      LazyQueries.started("token_2");
      await settle();

      assert.deepStrictEqual(posted()[1], [THEIR_SUBSCRIBE]);
    });
  });

  describe("a query whose arguments nest deep", () => {
    const DEEP_ARGS = [deepTermFixture("tuple")];
    const DEEP_SPELLED_ARGS = Serializer.serialize(
      Type.list(DEEP_ARGS),
      "server",
    );

    const deepQuery = (key) => ({...query(key), args: DEEP_ARGS});

    // The body text the given subscribe op of the query is sent as.
    const subscribeText = (key) =>
      `["subscribe",${JSON.stringify(key)},"MyApp.Board","tasks",${DEEP_SPELLED_ARGS}]`;

    it("asks the session for it with the text of its arguments", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(new Map([["a", deepQuery("a")]]));
      await settle();

      const [[op]] = posted();

      assert.equal(Utils.stringifyWellFormed(op), subscribeText("a"));
    });

    it("tells the tab leading the group the text of its arguments", () => {
      // eslint-disable-next-line hologram/no-term-field-access -- a sinon stub, not a term
      sinon.stub(Tabs, "leader").value(false);
      const posting = sinon.stub(Tabs, "postShown");

      LazyQueries.show(new Map([["a", deepQuery("a")]]));

      const [queries] = posting.firstCall.args;
      const [[key, cloned]] = structuredClone(queries);

      assert.equal(key, "a");
      assert.isNull(cloned.args);
      assert.equal(cloned.spelledArgs, DEEP_SPELLED_ARGS);
    });

    it("tells the tab leading the group only the parsed arguments of a shallow one", () => {
      // eslint-disable-next-line hologram/no-term-field-access -- a sinon stub, not a term
      sinon.stub(Tabs, "leader").value(false);
      const posting = sinon.stub(Tabs, "postShown");

      LazyQueries.show(shown("a"));

      assert.deepStrictEqual(posting.firstCall.args[0], [
        [
          "a",
          {
            args: SPELLED_ARGS,
            field: "tasks",
            module: "MyApp.Board",
            size:
              JSON.stringify(SPELLED_ARGS).length +
              "a".length +
              "MyApp.Board".length +
              "tasks".length,
          },
        ],
      ]);
    });

    it("tells the tab leading the group the parsed arguments when only a string holds brackets", () => {
      // eslint-disable-next-line hologram/no-term-field-access -- a sinon stub, not a term
      sinon.stub(Tabs, "leader").value(false);
      const posting = sinon.stub(Tabs, "postShown");

      const text = '\\"' + "[{".repeat(1_000);
      LazyQueries.show(
        new Map([["a", {...query("a"), args: [Type.bitstring(text)]}]]),
      );

      const [[_key, posted]] = posting.firstCall.args[0];

      assert.deepStrictEqual(
        posted.args,
        JSON.parse(
          Serializer.serialize(Type.list([Type.bitstring(text)]), "server"),
        ),
      );

      assert.notProperty(posted, "spelledArgs");
    });

    it("asks the session for it in the way of another tab that keeps it open", async () => {
      LazyQueries.started("token_1");

      LazyQueries.takeTab(
        "tab_2",
        [
          [
            "a",
            {
              args: null,
              field: "tasks",
              module: "MyApp.Board",
              size: DEEP_SPELLED_ARGS.length,
              spelledArgs: DEEP_SPELLED_ARGS,
            },
          ],
        ],
        [],
      );
      await settle();

      const [[op]] = posted();

      assert.equal(Utils.stringifyWellFormed(op), subscribeText("a"));
    });

    it("is asked in the next way once one was refused", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(new Map([["a", deepQuery("a")]]));
      LazyQueries.takeTab(
        "tab_2",
        [["a", {args: [1], field: "cards", module: "MyApp.Old", size: 0}]],
        [],
      );
      await settle();

      LazyQueries.refused("a", "stale", [LazyQueries.askedAs("a")]);
      await settle();

      assert.deepStrictEqual(posted()[1], [
        ["subscribe", "a", "MyApp.Old", "cards", [1]],
      ]);
    });
  });

  describe("a row handed over that this tab holds too", () => {
    const LAST = `t${LazyQueries.PAGE_SIZE}`;

    const handOver = (id) =>
      LazyQueries.takeTab(
        "tab_2",
        [],
        [
          {
            facts: {},
            id,
            refilled: false,
            row: {id, server_created_seq: 1},
            type: TASK,
            waiting: null,
          },
        ],
      );

    const told = (telling) =>
      telling.args
        .filter(([{kind}]) => kind === "held")
        .flatMap(([{records}]) => records.map(({id}) => id));

    beforeEach(async () => {
      globalThis.Hologram.sync.model = {
        [TASK]: {attributes: {id: "id"}, relationships: {}, serverOnly: []},
      };

      Model.reset();

      putTasks(LazyQueries.PAGE_SIZE + 1);

      LazyQueries.started("token_1");
      await settle();
    });

    afterEach(() => Model.reset());

    it("still waits for its page after a second answer about the one before", async () => {
      LazyQueries.held({[TASK]: ["t0"]});
      await settle();

      handOver(LAST);
      assert.isTrue(LazyQueries.isOwed(TASK, LAST));

      LazyQueries.held({[TASK]: ["t0"]});
      assert.isTrue(LazyQueries.isOwed(TASK, LAST));

      LazyQueries.held({[TASK]: [LAST]});
      assert.isFalse(LazyQueries.isOwed(TASK, LAST));
    });

    it("is filed without how far the log went at its page", () => {
      LocalDatabase.deleteRow(TASK, "t0");

      LazyQueries.takeTab(
        "tab_2",
        [],
        [
          {
            facts: {},
            id: "t0",
            logSeq: 9,
            refilled: false,
            row: {id: "t0"},
            type: TASK,
            waiting: null,
          },
        ],
      );

      assert.isTrue(LocalDatabase.isCarried(TASK, "t0"));
      assert.isNull(LocalDatabase.logSeq(TASK, "t0"));
    });

    it("waits no more once its page was answered without it, as it's gone", () => {
      handOver("t0");
      LocalDatabase.deleteRow(TASK, "t0");

      LazyQueries.held({});

      assert.isFalse(LazyQueries.isOwed(TASK, "t0"));
    });

    it("is handed back with the marks on it, and on no other row", () => {
      const telling = sinon.stub(Tabs, "post");
      const batch = pendingMoves("t0", "t1");

      batch.syncedWriteIndexes = new Set([0, 1]);

      LazyQueries.verified(TASK, "t0");
      handOver("t0");

      const [message] = telling.args
        .map(([posted]) => posted)
        .filter(({kind}) => kind === "held");

      Batches.reset();

      assert.deepStrictEqual(message.landed, [{indexes: [0], seq: 7}]);
    });

    it("is handed back at once when the session sent it, though its page wasn't answered", () => {
      const telling = sinon.stub(Tabs, "post");

      LazyQueries.verified(TASK, "t0");
      handOver("t0");

      assert.isFalse(LazyQueries.isOwed(TASK, "t0"));
      assert.deepStrictEqual(told(telling), ["t0"]);
    });
  });

  describe("the marks on the rows handed over", () => {
    const record = (id, likes) => ({
      facts: {},
      id,
      refilled: false,
      row: {id, likes},
      type: TASK,
      waiting: null,
    });

    const likes = (id) => LocalDatabase.getRow(TASK, id).likes;

    beforeEach(() => {
      globalThis.Hologram.sync.model = LIKES_MODEL;
      Model.reset();
    });

    afterEach(() => {
      Batches.reset();
      Model.reset();
    });

    describe("by the tab that leads", () => {
      it("are taken with a row filed, and with no other", () => {
        const batch = pendingMoves("t1", "t2", "t3");

        LocalDatabase.putRow(TASK, {id: "t2", likes: 1});

        LazyQueries.takeHeldRecords(
          [record("t1", 2), record("t2", 2)],
          [{indexes: [0, 1, 2], seq: 7}],
        );

        assert.deepStrictEqual(batch.syncedWriteIndexes, new Set([0]));
        assert.equal(likes("t1"), 2);
        assert.equal(likes("t2"), 2);
      });

      it("go in place of the marks of the page's copy replaced", () => {
        const batch = pendingMoves("t1");

        LocalDatabase.putRow(TASK, {id: "t1", likes: 2});
        LocalDatabase.markCarried(TASK, "t1");
        batch.include(new Set([`${TASK} t1`]));

        assert.equal(likes("t1"), 2);

        // The leader's copy is from before the move, so the move shows over it.
        LazyQueries.takeHeldRecords([record("t1", 5)], []);

        assert.equal(likes("t1"), 6);
      });

      it("can be missing, as from a tab of an older bundle", () => {
        pendingMoves("t1");

        LazyQueries.takeHeldRecords([record("t1", 2)]);

        assert.equal(likes("t1"), 3);
      });

      it("say nothing of a batch not held here", () => {
        const batch = pendingMoves("t1");

        LazyQueries.takeHeldRecords(
          [record("t1", 2)],
          [{indexes: [0], seq: 8}],
        );

        assert.isFalse(batch.isLanded(0));
      });
    });

    describe("by a tab whose page carried them", () => {
      it("are taken as page marks with a row filed, and with no other", () => {
        const batch = pendingMoves("t1", "t2");

        LocalDatabase.putRow(TASK, {id: "t2", likes: 1});
        LocalDatabase.markCarried(TASK, "t2");

        LazyQueries.takeTab(
          "tab_2",
          [],
          [record("t1", 2), record("t2", 2)],
          false,
          0,
          [{indexes: [0, 1], seq: 7}],
        );

        assert.deepStrictEqual(batch.includedWriteIndexes, new Set([0]));
        assert.deepStrictEqual(batch.syncedWriteIndexes, new Set());
        assert.equal(likes("t1"), 2);
        assert.equal(likes("t2"), 2);
      });
    });
  });

  describe("takeHeldRecords()", () => {
    // An own answer that changed the copy before is no part of the one taken.
    it("takes a later answer's word of how far the log went with a carried row it files", () => {
      LocalDatabase.markAnswered(TASK, "t1");
      LocalDatabase.putRow(TASK, {id: "t1"});
      LocalDatabase.markCarried(TASK, "t1");

      LazyQueries.takeHeldRecords([
        {
          facts: {},
          id: "t1",
          logSeq: 7,
          row: {id: "t1"},
          type: TASK,
          waiting: null,
        },
      ]);

      LocalDatabase.noteHeldLogSeq(TASK, "t1", 9);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 9);
    });

    describe("with an inverse set reversing a to-many of its rows", () => {
      beforeEach(() => {
        globalThis.Hologram.sync.model = {
          "MyApp.Tag": {
            attributes: {id: "id"},
            inverses: {
              tasks: {
                forward: "tags",
                reference: false,
                sort: [],
                toMany: true,
                type: "MyApp.Task",
              },
            },
            relationships: {},
            serverOnly: [],
          },
          "MyApp.Task": {
            attributes: {id: "id", title: "string"},
            relationships: {tags: {toMany: true, type: "MyApp.Tag"}},
            serverOnly: [],
          },
        };

        Model.reset();

        LocalDatabase.putRow("MyApp.Tag", {id: "g1"});
        LocalDatabase.putRow("MyApp.Tag", {id: "g2"});
        LocalDatabase.replaceFacts("MyApp.Tag", "tasks", "g1", ["t9"]);
      });

      const tasks = () =>
        Array.from(LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g1"));

      const record = (...tags) => ({
        facts: {tags},
        id: "t1",
        row: {id: "t1"},
        type: TASK,
        waiting: null,
      });

      // As a tab of a build whose inverse of the name reverses another relationship hands it over.
      const foreignTag = (id) => ({
        facts: {tasks: ["t7"]},
        id,
        inverses: {tasks: [TASK, "old_tags"]},
        row: {id},
        type: "MyApp.Tag",
        waiting: null,
      });

      it("adds a row it files to the set", () => {
        LazyQueries.takeHeldRecords([record("g1")]);

        assert.deepStrictEqual(tasks(), ["t9", "t1"]);
      });

      // The leader hands over a row the session vouched for with no links of its own.
      it("starts the set of a held row that has none", () => {
        LazyQueries.takeHeldRecords([record("g2", "g3")]);

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g2"),
          new Set(["t1"]),
        );

        assert.isFalse(LocalDatabase.hasFacts("MyApp.Tag", "tasks", "g3"));
      });

      it("takes a row it files without the pair out of the set", () => {
        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.markCarried(TASK, "t1");
        LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
        LocalDatabase.replaceFacts("MyApp.Tag", "tasks", "g1", ["t1", "t9"]);

        LazyQueries.takeHeldRecords([record()]);

        assert.deepStrictEqual(tasks(), ["t9"]);
      });

      it("works out the set of a row it files that names it another way", () => {
        globalThis.Hologram.sync.lazyTypes = [TASK, "MyApp.Tag"];

        LazyQueries.takeHeldRecords([
          record("g3"),
          {
            facts: {holders: ["t1"]},
            id: "g3",
            row: {id: "g3"},
            type: "MyApp.Tag",
            waiting: null,
          },
        ]);

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g3"),
          new Set(["t1"]),
        );
      });

      it("works out the set of a row it files that reverses something else there", () => {
        globalThis.Hologram.sync.lazyTypes = [TASK, "MyApp.Tag"];

        LazyQueries.takeHeldRecords([record("g3"), foreignTag("g3")]);

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g3"),
          new Set(["t1"]),
        );
      });

      it("works out the set of another tab's row that reverses something else there", () => {
        globalThis.Hologram.sync.lazyTypes = [TASK, "MyApp.Tag"];

        LazyQueries.takeTab("tab_2", [], [foreignTag("g3"), record("g3")]);

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g3"),
          new Set(["t1"]),
        );
      });

      // What is held of a lazy row's pairs can be a part of them.
      it("keeps the members of a set it works out, whether or not their own pairs are held", () => {
        globalThis.Hologram.sync.lazyTypes = [TASK, "MyApp.Tag"];

        LocalDatabase.markCarried("MyApp.Tag", "g1");
        LocalDatabase.putRow(TASK, {id: "t8"});
        LocalDatabase.replaceFacts(TASK, "tags", "t8", []);
        LocalDatabase.putRow(TASK, {id: "t9"});
        LocalDatabase.replaceFacts("MyApp.Tag", "tasks", "g1", ["t8", "t9"]);

        LazyQueries.takeHeldRecords([
          {
            facts: {},
            id: "g1",
            row: {id: "g1"},
            type: "MyApp.Tag",
            waiting: null,
          },
        ]);

        assert.deepStrictEqual(tasks(), ["t8", "t9"]);
      });

      it("keeps a member an answer filed another pair under", () => {
        globalThis.Hologram.sync.lazyTypes = [TASK, "MyApp.Tag"];

        LocalDatabase.markCarried("MyApp.Tag", "g1");
        LocalDatabase.putRow(TASK, {id: "t9"});

        // As the answer to a write adding the pair does.
        LocalDatabase.addFact(TASK, "tags", "t9", "g2");

        LazyQueries.takeHeldRecords([
          {
            facts: {},
            id: "g1",
            row: {id: "g1"},
            type: "MyApp.Tag",
            waiting: null,
          },
        ]);

        assert.deepStrictEqual(tasks(), ["t9"]);
      });

      // The set waits for the marker in the tab the record comes from.
      it("works out the set another tab's record leaves out", () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Tag"];

        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
        Deltas.apply({put_entity: {"MyApp.Tag": [{id: "g1"}]}});

        const [held] = LocalDatabase.records(["MyApp.Tag g1"]);
        assert.deepStrictEqual(held.facts, {});

        LocalDatabase.reset();
        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
        LazyQueries.takeHeldRecords([held]);

        assert.deepStrictEqual(tasks(), ["t1"]);
      });

      // A tab that follows can hear the record before it learns what is complete.
      it("keeps a set a page filed that the record leaves out until the marker", () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Tag"];

        LocalDatabase.markCarried("MyApp.Tag", "g1");

        LazyQueries.takeHeldRecords([
          {
            facts: {},
            id: "g1",
            row: {id: "g1"},
            type: "MyApp.Tag",
            waiting: null,
          },
        ]);

        assert.deepStrictEqual(tasks(), ["t9"]);

        LocalDatabase.putRow(TASK, {id: "t1"});
        LocalDatabase.replaceFacts(TASK, "tags", "t1", ["g1"]);
        LocalDatabase.markAllSynced();

        assert.deepStrictEqual(tasks(), ["t1"]);
      });

      it("takes a member no pair names out of a set the record leaves out once the source type is synced", () => {
        globalThis.Hologram.sync.lazyTypes = ["MyApp.Tag"];

        LocalDatabase.markAllSynced();
        LocalDatabase.markCarried("MyApp.Tag", "g1");

        LazyQueries.takeHeldRecords([
          {
            facts: {},
            id: "g1",
            row: {id: "g1"},
            type: "MyApp.Tag",
            waiting: null,
          },
        ]);

        assert.deepStrictEqual(tasks(), []);
      });

      it("works out the set of another tab's row that names it another way", () => {
        globalThis.Hologram.sync.lazyTypes = [TASK, "MyApp.Tag"];

        LazyQueries.takeTab(
          "tab_2",
          [],
          [
            {
              facts: {holders: ["t1"]},
              id: "g3",
              row: {id: "g3"},
              type: "MyApp.Tag",
              waiting: null,
            },
            record("g3"),
          ],
        );

        assert.deepStrictEqual(
          LocalDatabase.baseTargetIds("MyApp.Tag", "tasks", "g3"),
          new Set(["t1"]),
        );
      });

      // Nothing vouched for the pair yet.
      it("leaves the set alone for a row another tab's page carried", () => {
        LazyQueries.takeTab("tab_2", [], [record("g1")]);

        assert.isTrue(LocalDatabase.isCarried(TASK, "t1"));
        assert.deepStrictEqual(tasks(), ["t9"]);
      });
    });

    it("takes how far the log went with each row it files", () => {
      const record = (id, extra = {}) => ({
        facts: {},
        id,
        row: {id},
        type: TASK,
        waiting: null,
        ...extra,
      });

      LocalDatabase.putRow(TASK, {id: "t2"});
      LocalDatabase.markCarried(TASK, "t2");
      LocalDatabase.noteLogSeq(TASK, "t2", 5);

      LocalDatabase.putRow(TASK, {id: "t3"});
      LocalDatabase.noteLogSeq(TASK, "t3", 5);

      LazyQueries.takeHeldRecords([
        record("t1", {logSeq: 7}),
        record("t2"),
        record("t3", {logSeq: 7}),
      ]);

      assert.equal(LocalDatabase.logSeq(TASK, "t1"), 7);
      assert.isNull(LocalDatabase.logSeq(TASK, "t2"));
      assert.equal(LocalDatabase.logSeq(TASK, "t3"), 5);
    });
  });

  describe("keepsCurrent()", () => {
    beforeEach(async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();
    });

    it("is true for a ready query the session answered", () => {
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);

      assert.isTrue(LazyQueries.keepsCurrent("a"));
    });

    it("is true for a count the session answered", () => {
      LazyQueries.answered("a");
      LocalDatabase.putLiveCount("a", 0);

      assert.isTrue(LazyQueries.keepsCurrent("a"));
    });

    it("is false for a query only an earlier session answered", async () => {
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);

      LazyQueries.started("token_2");
      await settle();

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });

    it("is false for a query whose answer a reset wiped", () => {
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);
      assert.isTrue(LazyQueries.keepsCurrent("a"));

      LocalDatabase.reset();

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });

    it("is false for a query the session refused", () => {
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);
      LazyQueries.refused("a", "limit");

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });

    it("is true once the session answered a query it refused before", () => {
      LazyQueries.refused("a", "limit");
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);

      assert.isTrue(LazyQueries.keepsCurrent("a"));
    });

    it("is false once no session serves the tab", () => {
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);
      LazyQueries.disconnected();

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });

    it("is false for a query being closed and opened again, whatever an answer from before says", async () => {
      showNextPage();
      LazyQueries.show(shown("a"));
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });

    it("is true for a query the page no longer shows and keeps open", () => {
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);
      LazyQueries.show(shown());

      assert.isTrue(LazyQueries.keepsCurrent("a"));
    });

    it("is false for a query of a left page", () => {
      LazyQueries.answered("a");
      showNextPage();
      LocalDatabase.readyQuery("a", [], null);

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });
  });
});
