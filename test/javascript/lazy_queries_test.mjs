"use strict";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import Client from "../../assets/js/client.mjs";
import LazyQueries from "../../assets/js/lazy_queries.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("LazyQueries", () => {
  const PROJECT = "MyApp.Project";
  const TASK = "MyApp.Task";

  let clock, originalSync, posting;

  const ARGS = [Type.integer(1), Type.bitstring("abc")];
  const SPELLED_ARGS = JSON.parse(
    Serializer.serialize(Type.list(ARGS), "server"),
  );

  const shown = (...keys) =>
    new Map(
      keys.map((key) => [
        key,
        {args: ARGS, field: "tasks", module: "MyApp.Board"},
      ]),
    );

  const subscribe = (key) => [
    "subscribe",
    key,
    "MyApp.Board",
    "tasks",
    SPELLED_ARGS,
  ];

  const settle = () => clock.tickAsync(0);

  const posted = () => posting.args.map(([_token, ops]) => ops);

  const putTasks = (count) => {
    for (let index = 0; index < count; index += 1) {
      LocalDatabase.putRow(TASK, {id: `t${index}`, server_created_seq: index});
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

      sinon.assert.calledOnceWithExactly(posting, "token_1", [subscribe("a")]);
    });

    it("asks the session to close a query that left the screen, and forgets its answer", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a", "b"));
      await settle();

      LocalDatabase.readyQuery("a", [], null);
      LocalDatabase.putLiveCount("a", 3);

      LazyQueries.show(shown("b"));
      await settle();

      assert.deepStrictEqual(posted()[1], [["release", "a"]]);
      assert.isNull(LocalDatabase.queryState("a"));
      assert.isNull(LocalDatabase.liveCount("a"));
    });

    it("asks again for a query that left the screen and came back while a POST was out", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown("a", "b"));
      LazyQueries.show(shown("b"));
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

      LazyQueries.show(shown());
      await settle();

      assert.deepStrictEqual(
        posted()
          .slice(2)
          .map((ops) => ops.map(([op, key]) => [op, key[0]])),
        [[["release", "a"]], [["release", "b"]]],
      );
    });

    it("asks nothing for a query that came and went while a POST was out", async () => {
      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      LazyQueries.show(shown("a", "b"));
      LazyQueries.show(shown("a"));
      await settle();

      assert.deepStrictEqual(posted(), [[subscribe("a")]]);
    });

    it("asks nothing while no session serves the tab", async () => {
      LazyQueries.show(shown("a"));
      await settle();

      sinon.assert.notCalled(posting);
    });

    it("keeps a carried answer that left the screen while no session serves the tab", () => {
      LocalDatabase.carryQueries({a: ["t1"]});

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown());

      assert.equal(LocalDatabase.queryState("a"), "carried");
    });

    it("keeps a restored count that left the screen while no session serves the tab", () => {
      LocalDatabase.syncCounts = {"MyApp.Board/total/a": 3};

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown());

      assert.deepStrictEqual(LocalDatabase.syncCounts, {
        "MyApp.Board/total/a": 3,
      });
    });

    it("forgets a live count that left the screen while no session serves the tab", () => {
      LocalDatabase.carryQueries({a: null});

      LazyQueries.show(shown("a"));
      LocalDatabase.putLiveCount("a", 5);
      LazyQueries.show(shown());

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

    it("keeps an answer a page carried that its render doesn't show until a session starts", () => {
      LocalDatabase.carryQueries({a: ["t1"]});
      LazyQueries.pageCarried(["a"]);

      LazyQueries.show(shown());
      assert.equal(LocalDatabase.queryState("a"), "carried");

      LazyQueries.started("token_1");
      assert.isNull(LocalDatabase.queryState("a"));
    });

    it("forgets a ready answer that left the screen while no session serves the tab", () => {
      LazyQueries.show(shown("a"));
      LocalDatabase.readyQuery("a", [], null);

      LazyQueries.show(shown());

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

    it("sends subscribes too long for one POST in several", async () => {
      LazyQueries.started("token_1");

      const longKey = (letter) => letter.repeat(LazyQueries.MAX_LENGTH / 2 + 1);

      LazyQueries.show(shown(longKey("a"), longKey("b")));
      await settle();

      assert.deepStrictEqual(
        posted().map((ops) => ops.map(([_op, key]) => key[0])),
        [["a"], ["b"]],
      );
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

  describe("started()", () => {
    it("presents every lazy row held and opens every query on screen", async () => {
      LocalDatabase.putRow(PROJECT, {id: "p1", server_created_seq: 1});
      putTasks(2);

      LazyQueries.show(shown("a", "b"));
      LazyQueries.started("token_1");
      await settle();

      sinon.assert.calledOnceWithExactly(posting, "token_1", [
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
      ]);
    });

    it("forgets the answers kept while no session served the tab", () => {
      LocalDatabase.carryQueries({a: ["t1"]});

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown());
      LazyQueries.started("token_1");

      assert.isNull(LocalDatabase.queryState("a"));
    });

    it("leaves an answer kept meanwhile that is on screen again", () => {
      LocalDatabase.carryQueries({a: ["t1"]});

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown());
      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");

      assert.equal(LocalDatabase.queryState("a"), "carried");
    });

    it("leaves an answer a page carried again, before its render", () => {
      LocalDatabase.carryQueries({a: ["t1"]});

      LazyQueries.show(shown("a"));
      LazyQueries.show(shown());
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
        ["token_1", [subscribe("a")]],
        ["token_2", [subscribe("a")]],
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

      answer(null);
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(
        posting.args.map(([token]) => token),
        ["token_1", "token_2"],
      );
    });

    it("sends a page of rows once the one before it was answered, and the queries with the first", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);

      LazyQueries.show(shown("a"));
      LazyQueries.started("token_1");
      await settle();

      assert.equal(posting.callCount, 1);
      assert.equal(posted()[0][0][1][TASK].length, LazyQueries.PAGE_SIZE);
      assert.deepStrictEqual(posted()[0][1], subscribe("a"));

      LazyQueries.held();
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
      LazyQueries.held();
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
      LazyQueries.held();
      await settle();

      assert.equal(posting.callCount, 1);
    });
  });

  describe("presentAll()", () => {
    it("presents the rows kept from before a refill with no number", async () => {
      putTasks(1);

      LazyQueries.started("token_1");
      await settle();
      LazyQueries.held();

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
    for (const status of [null, 408, 429, 503]) {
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

    it("closes a query it may have opened that left the screen meanwhile", async () => {
      posting.onFirstCall().resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown());
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(posted()[1], [["release", "a"]]);
    });

    it("opens a query it may have closed that came back meanwhile", async () => {
      posting.onSecondCall().resolves(null);

      LazyQueries.started("token_1");
      LazyQueries.show(shown("a"));
      await settle();

      LazyQueries.show(shown());
      LazyQueries.show(shown("a"));
      await settle();
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      assert.deepStrictEqual(posted()[2], [subscribe("a")]);
    });

    it("isn't made again when the server refused it", async () => {
      putTasks(LazyQueries.PAGE_SIZE + 1);
      posting.onFirstCall().resolves(400);

      LazyQueries.started("token_1");
      await clock.tickAsync(LazyQueries.RETRY_DELAY_MS);

      // The next page doesn't wait for an answer that never comes.
      assert.equal(posting.callCount, 2);
      assert.equal(posted()[1][0][1][TASK][0][0], `t${LazyQueries.PAGE_SIZE}`);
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

      LazyQueries.show(shown("b"));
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

      LazyQueries.show(shown("b"));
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

      LazyQueries.refused("b", "stale");
      LazyQueries.show(shown("b"));
      await settle();

      assert.deepStrictEqual(posted().slice(1), [[["release", "a"]]]);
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
      LazyQueries.show(shown());
      LazyQueries.show(shown("a"));
      LazyQueries.answered("a");
      LocalDatabase.readyQuery("a", [], null);

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });

    it("is false for a query that left the screen", () => {
      LazyQueries.answered("a");
      LazyQueries.show(shown());
      LocalDatabase.readyQuery("a", [], null);

      assert.isFalse(LazyQueries.keepsCurrent("a"));
    });
  });
});
