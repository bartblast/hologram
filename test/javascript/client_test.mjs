"use strict";

import {
  assert,
  collectGarbage,
  componentRegistryEntryFixture,
  defineRuntimeGlobals,
  encodedSubscriptionReceiptKey,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import AwaitedReplies from "../../assets/js/awaited_replies.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Config from "../../assets/js/config.mjs";
import Connection from "../../assets/js/connection.mjs";
import ERTS from "../../assets/js/erts.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import HttpTransport from "../../assets/js/http_transport.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("Client", () => {
  describe("bindSubscriptions()", () => {
    const epoch = 5;

    let answers,
      fetchStub,
      originalDomEpoch,
      originalInstanceId,
      originalInstanceToken,
      originalRegistryEpoch,
      originalSwitchNumber,
      reconnectStub;

    const receipt = (channel, token) =>
      Type.tuple([
        Type.atom(channel),
        Type.bitstring("page"),
        Type.bitstring(token),
      ]);

    const putReceipts = (...receipts) =>
      App.subscriptionReceiptRegistry.merge(Type.list(receipts), Type.list());

    const requestBody = (switchNumber, ...tokens) =>
      Serializer.serialize(
        Type.map([
          [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
          [
            Type.atom("receipts"),
            Type.list(tokens.map((token) => Type.bitstring(token))),
          ],
          [
            Type.bitstring("instance_token"),
            Type.bitstring("test-instance-token"),
          ],
          [Type.bitstring("switch_number"), Type.integer(switchNumber)],
          [Type.bitstring("last_grant_id"), Type.integer(0)],
          [Type.bitstring("stream_handshake_id"), Type.bitstring("")],
        ]),
        "server",
      );

    const requestUrls = () => fetchStub.args.map(([url]) => url);

    // Leaves the page the way a navigation does (see PageTransition.show).
    const leavePage = () => {
      PageEpochs.domEpoch = epoch + 1;
      Client.abortBinding();
    };

    // Each request waits for the test to answer it, and ends when it's aborted.
    beforeEach(() => {
      answers = [];

      fetchStub = sinon.stub(globalThis, "fetch").callsFake(
        (_url, {signal} = {}) =>
          new Promise((resolve, reject) => {
            answers.push({resolve, reject});

            signal?.addEventListener("abort", () => reject(signal.reason));
          }),
      );

      reconnectStub = sinon.stub(Sse, "reconnect").resolves();

      App.subscriptionReceiptRegistry.entries.clear();
      App.subscriptionReceiptRegistry.releaseClaims();

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";

      originalDomEpoch = PageEpochs.domEpoch;
      originalRegistryEpoch = PageEpochs.registryEpoch;
      PageEpochs.domEpoch = epoch;
      PageEpochs.registryEpoch = epoch;

      // The requests of a test are numbered from 1001.
      originalSwitchNumber = Client.switchNumber;
      Client.switchNumber = 1_000;
      sinon.stub(Date, "now").returns(1_000);

      IdentityTracker.init("1.tag-1");
    });

    // A run a failed test left under way would hold back the requests of the tests after it. The
    // wait needs the real timers back.
    afterEach(async () => {
      sinon.restore();

      Client.abortBinding();
      await waitForEventLoop();

      App.subscriptionReceiptRegistry.entries.clear();
      App.subscriptionReceiptRegistry.releaseClaims();
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
      PageEpochs.domEpoch = originalDomEpoch;
      PageEpochs.registryEpoch = originalRegistryEpoch;
      Client.switchNumber = originalSwitchNumber;

      IdentityTracker.documentPeriod = null;
      IdentityTracker.period = null;
      IdentityTracker.periods = new Set();
      IdentityTracker.tag = null;
    });

    it("tells the last grant the tab had heard of", async () => {
      App.subscriptionReceiptRegistry.startStream("test-handshake-id");
      App.subscriptionReceiptRegistry.lastGrantId = 7;

      try {
        const run = Client.bindSubscriptions(epoch);
        await waitForEventLoop();

        const expected = Type.map([
          [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
          [Type.atom("receipts"), Type.list()],
          [
            Type.bitstring("instance_token"),
            Type.bitstring("test-instance-token"),
          ],
          [Type.bitstring("switch_number"), Type.integer(1_001)],
          [Type.bitstring("last_grant_id"), Type.integer(7)],
          [
            Type.bitstring("stream_handshake_id"),
            Type.bitstring("test-handshake-id"),
          ],
        ]);

        assert.equal(
          fetchStub.firstCall.args[1].body,
          Serializer.serialize(expected, "server"),
        );

        answers[0].resolve({ok: true});
        await run;
      } finally {
        App.subscriptionReceiptRegistry.lastGrantId = 0;
        App.subscriptionReceiptRegistry.streamHandshakeId = null;
      }
    });

    it("posts the receipts the tab holds", async () => {
      putReceipts(receipt("room_a", "token-a"), receipt("room_b", "token-b"));

      const run = Client.bindSubscriptions(epoch);

      sinon.assert.calledOnceWithExactly(fetchStub, "/hologram/subscriptions", {
        method: "POST",
        headers: {"Content-Type": "application/json"},
        body: requestBody(1_001, "token-a", "token-b"),
        signal: sinon.match.instanceOf(AbortSignal),
      });

      answers[0].resolve({ok: true});
      await run;

      sinon.assert.calledOnce(fetchStub);
      sinon.assert.notCalled(reconnectStub);
    });

    it("sends the receipts held then once more after a failed request", async () => {
      putReceipts(receipt("room_a", "token-a"));

      const run = Client.bindSubscriptions(epoch);

      putReceipts(receipt("room_b", "token-b"));
      answers[0].reject(new TypeError("Failed to fetch"));
      await waitForEventLoop();

      sinon.assert.calledTwice(fetchStub);

      assert.equal(
        fetchStub.secondCall.args[1].body,
        requestBody(1_002, "token-a", "token-b"),
      );

      answers[1].resolve({ok: true});
      await run;

      sinon.assert.calledTwice(fetchStub);
      sinon.assert.notCalled(reconnectStub);
    });

    it("numbers each request higher than the one before", async () => {
      const run = Client.bindSubscriptions(epoch);

      IdentityTracker.observe("2.tag-2");
      answers[0].resolve({ok: true});
      await waitForEventLoop();

      answers[1].resolve({ok: false, status: 500});
      await waitForEventLoop();

      answers[2].resolve({ok: true});
      await run;

      assert.deepStrictEqual(
        fetchStub.args.map(([_url, {body}]) => body),
        [requestBody(1_001), requestBody(1_002), requestBody(1_003)],
      );
    });

    it("sends the request once more when it isn't answered in time", async () => {
      const timers = sinon.useFakeTimers();

      const run = Client.bindSubscriptions(epoch);

      await timers.tickAsync(Config.clientFetchTimeoutMs - 1);
      sinon.assert.calledOnce(fetchStub);

      await timers.tickAsync(1);
      sinon.assert.calledTwice(fetchStub);

      answers[1].resolve({ok: true});
      await run;

      sinon.assert.notCalled(reconnectStub);
    });

    it("reopens the stream after two refused requests", async () => {
      const run = Client.bindSubscriptions(epoch);

      answers[0].resolve({ok: false, status: 404});
      await waitForEventLoop();

      sinon.assert.notCalled(reconnectStub);

      answers[1].resolve({ok: false, status: 404});
      await run;

      sinon.assert.calledTwice(fetchStub);
      sinon.assert.calledOnceWithExactly(reconnectStub, {closeFirst: true});
    });

    describe("when the identity changes while the request is out", () => {
      it("sends the receipts held then", async () => {
        putReceipts(receipt("room_a", "token-a"));

        const run = Client.bindSubscriptions(epoch);

        IdentityTracker.observe("2.tag-2");
        App.subscriptionReceiptRegistry.entries.clear();
        putReceipts(receipt("room_a", "token-a2"));

        answers[0].resolve({ok: true});
        await waitForEventLoop();

        sinon.assert.calledTwice(fetchStub);
        assert.equal(
          fetchStub.secondCall.args[1].body,
          requestBody(1_002, "token-a2"),
        );

        answers[1].resolve({ok: true});
        await run;

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.notCalled(reconnectStub);
      });

      it("still sends once more after a failure", async () => {
        const run = Client.bindSubscriptions(epoch);

        IdentityTracker.observe("2.tag-2");
        answers[0].resolve({ok: true});
        await waitForEventLoop();

        answers[1].resolve({ok: false, status: 500});
        await waitForEventLoop();

        sinon.assert.calledThrice(fetchStub);

        answers[2].resolve({ok: true});
        await run;

        sinon.assert.calledThrice(fetchStub);
        sinon.assert.notCalled(reconnectStub);
      });

      it("reopens the stream when it changes again", async () => {
        const run = Client.bindSubscriptions(epoch);

        IdentityTracker.observe("2.tag-2");
        answers[0].resolve({ok: true});
        await waitForEventLoop();

        IdentityTracker.observe("3.tag-3");
        answers[1].resolve({ok: true});
        await run;

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.calledOnceWithExactly(reconnectStub, {closeFirst: true});
      });
    });

    describe("when the page is left", () => {
      it("aborts the request and doesn't send it again", async () => {
        const run = Client.bindSubscriptions(epoch);

        leavePage();
        await run;

        assert.isTrue(fetchStub.firstCall.args[1].signal.aborted);
        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(reconnectStub);
      });

      it("doesn't reopen the stream after the second request", async () => {
        const run = Client.bindSubscriptions(epoch);

        answers[0].resolve({ok: false, status: 500});
        await waitForEventLoop();

        leavePage();
        await run;

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.notCalled(reconnectStub);
      });
    });

    it("calls off the run before it and sends once that one has ended", async () => {
      const firstRun = Client.bindSubscriptions(epoch);

      PageEpochs.domEpoch = epoch + 1;
      PageEpochs.registryEpoch = epoch + 1;

      const secondRun = Client.bindSubscriptions(epoch + 1);

      assert.isTrue(fetchStub.firstCall.args[1].signal.aborted);
      sinon.assert.calledOnce(fetchStub);

      await firstRun;
      await waitForEventLoop();

      sinon.assert.calledTwice(fetchStub);

      answers[1].resolve({ok: true});
      await secondRun;

      sinon.assert.calledTwice(fetchStub);
      sinon.assert.notCalled(reconnectStub);
    });

    it("sends only the latest of the runs that waited for one before them", async () => {
      const runs = [Client.bindSubscriptions(epoch)];

      for (const nextEpoch of [epoch + 1, epoch + 2]) {
        PageEpochs.domEpoch = nextEpoch;
        PageEpochs.registryEpoch = nextEpoch;
        runs.push(Client.bindSubscriptions(nextEpoch));
      }

      await waitForEventLoop();

      sinon.assert.calledTwice(fetchStub);

      answers[1].resolve({ok: true});
      await Promise.all(runs);

      sinon.assert.calledTwice(fetchStub);
      sinon.assert.notCalled(reconnectStub);
    });

    describe("the requests that wait for it", () => {
      const pageModule = Type.alias("MyPage");

      const command = Type.commandStruct({
        name: Type.atom("my_command"),
        params: Type.map(),
        target: Type.bitstring("my_target"),
      });

      // Built in the tests, not while the file loads: the first Headers loads Node's messaging code,
      // which has to wait for the warm-up in tabs_test.mjs.
      const notPage = () => ({headers: new Headers(), ok: true});

      const pagePath = "/my-page";
      const pageUrl = `${window.location.origin}${pagePath}`;

      const fetchPage = (opts = {}) =>
        Client.fetchPage(pageModule, sinon.stub(), sinon.stub(), {
          pagePath,
          ...opts,
        });

      // The reply is of no interest here.
      const sendCommand = () => Client.sendCommand(command).catch(() => {});

      beforeEach(() => {
        ComponentRegistry.clear();

        ComponentRegistry.putEntry(
          Type.bitstring("my_target"),
          componentRegistryEntryFixture({module: Type.alias("MyComponent")}),
        );
      });

      afterEach(() => ComponentRegistry.clear());

      it("holds back a command", async () => {
        const run = Client.bindSubscriptions(epoch);
        const sending = sendCommand();

        await waitForEventLoop();
        assert.deepStrictEqual(requestUrls(), ["/hologram/subscriptions"]);

        answers[0].resolve({ok: true});
        await run;
        await waitForEventLoop();

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          "/hologram/command",
        ]);

        answers[1].reject(new TypeError("Failed to fetch"));
        await sending;
      });

      it("holds back a navigation's page request, which claims the receipts held then", async () => {
        const run = Client.bindSubscriptions(epoch);
        const fetching = fetchPage();

        await waitForEventLoop();
        assert.deepStrictEqual(requestUrls(), ["/hologram/subscriptions"]);
        assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);

        putReceipts(receipt("room_a", "token-a"));
        answers[0].resolve({ok: true});
        await run;
        await waitForEventLoop();

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          pageUrl,
        ]);

        const [claim] = App.subscriptionReceiptRegistry.claims;
        assert.equal(claim.size, 1);

        answers[1].resolve(notPage());
        await fetching;
      });

      it("numbers a navigation's page request higher than its own", async () => {
        const run = Client.bindSubscriptions(epoch);
        const fetching = fetchPage();

        answers[0].resolve({ok: true});
        await run;
        await waitForEventLoop();

        assert.equal(fetchStub.firstCall.args[1].body, requestBody(1_001));

        assert.equal(
          fetchStub.secondCall.args[1].body,
          Serializer.serialize(
            Client.buildPageRequestPayload(false, 1_002),
            "server",
          ),
        );

        answers[1].resolve(notPage());
        await fetching;
      });

      it("lets both go once it has failed", async () => {
        const run = Client.bindSubscriptions(epoch);
        const sending = sendCommand();
        const fetching = fetchPage();

        answers[0].reject(new TypeError("Failed to fetch"));
        await waitForEventLoop();

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          "/hologram/subscriptions",
        ]);

        answers[1].reject(new TypeError("Failed to fetch"));
        await run;
        await waitForEventLoop();

        assert.sameMembers(requestUrls().slice(2), [
          "/hologram/command",
          pageUrl,
        ]);

        answers[2].resolve(notPage());
        answers[3].resolve(notPage());
        await Promise.all([sending, fetching]);
      });

      it("holds back a command until the run that replaced it has ended too", async () => {
        Client.bindSubscriptions(epoch);
        const sending = sendCommand();

        const secondRun = Client.bindSubscriptions(epoch);
        await waitForEventLoop();

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          "/hologram/subscriptions",
        ]);

        answers[1].resolve({ok: true});
        await secondRun;
        await waitForEventLoop();

        assert.equal(requestUrls()[2], "/hologram/command");

        answers[2].reject(new TypeError("Failed to fetch"));
        await sending;
      });

      // Sent after them, it would change the subscriptions of the page mounted since.
      it("sends a command whose page is left ahead of the next page's subscriptions", async () => {
        Client.bindSubscriptions(epoch);
        const sending = Client.sendCommand(command, epoch).catch(() => {});
        await waitForEventLoop();

        leavePage();
        PageEpochs.registryEpoch = epoch + 1;
        const secondRun = Client.bindSubscriptions(epoch + 1);
        await waitForEventLoop();

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          "/hologram/command",
          "/hologram/subscriptions",
        ]);

        answers[1].reject(new TypeError("Failed to fetch"));
        answers[2].resolve({ok: true});
        await Promise.all([sending, secondRun]);
      });

      describe("when the user can have changed meanwhile", () => {
        let originalDataLayer, originalUserSeal, warnStub;

        // Holds a command back, runs the given change and leaves the page for one holding another
        // seal, as every page does, each seal being encrypted anew.
        const sendAcross = async (change) => {
          globalThis.Hologram.pageUserSeal = "seal-1";

          Client.bindSubscriptions(epoch);
          const sending = Client.sendCommand(command, epoch).catch(() => {});
          await waitForEventLoop();

          // On the list of the replies its page waits for already.
          assert.deepStrictEqual(AwaitedReplies.list(epoch), [
            {command: "my_command"},
          ]);

          change();
          leavePage();
          PageEpochs.registryEpoch = epoch + 1;
          globalThis.Hologram.pageUserSeal = "seal-2";
          await waitForEventLoop();

          return sending;
        };

        const assertDropped = () => {
          assert.deepStrictEqual(requestUrls(), ["/hologram/subscriptions"]);

          sinon.assert.calledOnceWithExactly(
            warnStub,
            "Hologram: dropped a command that was waiting to be sent when the logged-in user changed:",
            ":my_command",
          );

          assert.deepStrictEqual(AwaitedReplies.list(epoch), []);
        };

        const assertSentWithOwnSeal = () => {
          assert.deepStrictEqual(requestUrls(), [
            "/hologram/subscriptions",
            "/hologram/command",
          ]);

          assert.equal(
            fetchStub.secondCall.args[1].headers["X-Hologram-User-Seal"],
            "seal-1",
          );

          sinon.assert.notCalled(warnStub);
        };

        beforeEach(() => {
          originalDataLayer = Hologram.dataLayer;
          originalUserSeal = globalThis.Hologram.pageUserSeal;
          warnStub = sinon.stub(console, "warn");
        });

        afterEach(() => {
          Hologram.dataLayer = originalDataLayer;
          globalThis.Hologram.pageUserSeal = originalUserSeal;
          warnStub.restore();
        });

        describe("with a data layer", () => {
          let changes;

          beforeEach(() => {
            changes = 0;

            Hologram.dataLayer = {
              actorKeyChanges: () => changes,
              catchUpIdentity: () => {},
              commandIdentity: () => null,
            };
          });

          it("sends no command of the previous user", async () => {
            await sendAcross(() => {
              changes = 1;
            });

            assertDropped();
          });

          it("sends a command of the same user, whose session changed", async () => {
            const sending = sendAcross(() =>
              IdentityTracker.observe("2.tag-2"),
            );
            await waitForEventLoop();
            await waitForEventLoop();

            assertSentWithOwnSeal();

            answers[1].reject(new TypeError("Failed to fetch"));
            await sending;
          });
        });

        describe("without a data layer", () => {
          beforeEach(() => {
            Hologram.dataLayer = null;
          });

          it("sends no command of an ended identity", async () => {
            await sendAcross(() => IdentityTracker.observe("2.tag-2"));

            assertDropped();
          });

          it("sends a command of the same identity", async () => {
            const sending = sendAcross(() => {});
            await waitForEventLoop();
            await waitForEventLoop();

            assertSentWithOwnSeal();

            answers[1].reject(new TypeError("Failed to fetch"));
            await sending;
          });
        });
      });

      // Its request would bind the tab to a page that is never shown.
      it("sends no page request of a navigation another one took over from meanwhile", async () => {
        const run = Client.bindSubscriptions(epoch);
        const onSuccess = sinon.stub();
        const onNotPage = sinon.stub();
        const previousClaim = App.subscriptionReceiptRegistry.claim();
        let isTakenOver = false;

        const fetching = Client.fetchPage(pageModule, onSuccess, onNotPage, {
          isTakenOver: () => isTakenOver,
          pagePath,
          previousClaim,
        });

        isTakenOver = true;
        answers[0].resolve({ok: true});
        await Promise.all([run, fetching]);

        assert.deepStrictEqual(requestUrls(), ["/hologram/subscriptions"]);
        assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
        assert.equal(Client.switchNumber, 1_001);
        sinon.assert.notCalled(onSuccess);
        sinon.assert.calledOnce(onNotPage);
      });

      it("doesn't hold back a prefetch", async () => {
        const run = Client.bindSubscriptions(epoch);
        const fetching = fetchPage({isPrefetch: true});

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          pageUrl,
        ]);

        answers[0].resolve({ok: true});
        answers[1].resolve(notPage());
        await Promise.all([run, fetching]);
      });

      it("holds back nothing once it has ended", async () => {
        const run = Client.bindSubscriptions(epoch);
        answers[0].resolve({ok: true});
        await run;

        // Both are sent in the same tick.
        const sending = sendCommand();
        const fetching = fetchPage();

        assert.deepStrictEqual(requestUrls(), [
          "/hologram/subscriptions",
          "/hologram/command",
          pageUrl,
        ]);

        answers[1].reject(new TypeError("Failed to fetch"));
        answers[2].resolve(notPage());
        await Promise.all([sending, fetching]);
      });
    });
  });

  describe("buildCommandPayload()", () => {
    const module = Type.alias("MyComponent");

    const name = Type.atom("my_command");

    const params = Type.map([
      [Type.atom("param_1"), Type.integer(1)],
      [Type.atom("param2"), Type.integer(2)],
    ]);

    const target = Type.bitstring("my_target");

    const command = Type.commandStruct({name, params, target});

    let originalInstanceId, originalInstanceToken;

    beforeEach(() => {
      ComponentRegistry.clear();
      App.subscriptionReceiptRegistry.entries.clear();

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";
    });

    afterEach(() => {
      App.subscriptionReceiptRegistry.entries.clear();
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
    });

    it("builds command payload when target component is registered", () => {
      const entry = componentRegistryEntryFixture({module: module});
      ComponentRegistry.putEntry(target, entry);

      const result = Client.buildCommandPayload(command);

      const expected = Type.map([
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.atom("module"), module],
        [Type.atom("name"), name],
        [Type.atom("params"), params],
        [Type.atom("sub_receipts"), Type.list([])],
        [Type.atom("target"), target],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("includes the tokens held in the subscription receipt registry", () => {
      const entry = componentRegistryEntryFixture({module: module});
      ComponentRegistry.putEntry(target, entry);

      App.subscriptionReceiptRegistry.entries.set(
        encodedSubscriptionReceiptKey(Type.atom("room_a"), "page"),
        Type.tuple([
          Type.atom("room_a"),
          Type.bitstring("page"),
          Type.bitstring("token-a"),
        ]),
      );

      App.subscriptionReceiptRegistry.entries.set(
        encodedSubscriptionReceiptKey(Type.atom("room_b"), "comp_1"),
        Type.tuple([
          Type.atom("room_b"),
          Type.bitstring("comp_1"),
          Type.bitstring("token-b"),
        ]),
      );

      const result = Client.buildCommandPayload(command);

      assert.deepStrictEqual(
        Erlang_Maps["get/2"](Type.atom("sub_receipts"), result),
        Type.list([Type.bitstring("token-a"), Type.bitstring("token-b")]),
      );
    });

    describe("with a data layer", () => {
      let originalDataLayer;

      beforeEach(() => {
        originalDataLayer = Hologram.dataLayer;

        ComponentRegistry.putEntry(
          target,
          componentRegistryEntryFixture({module: module}),
        );
      });

      afterEach(() => {
        Hologram.dataLayer = originalDataLayer;
      });

      it("names the identity the tab follows, its model and its protocol version", () => {
        Hologram.dataLayer = {
          commandIdentity: () => ({
            dataModelDigest: "model-1",
            identityTag: "1.tag-1",
            protocolVersion: 3,
          }),
        };

        const result = Client.buildCommandPayload(command);

        const expected = Type.map([
          [Type.atom("identity_tag"), Type.bitstring("1.tag-1")],
          [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
          [
            Type.bitstring("instance_token"),
            Type.bitstring("test-instance-token"),
          ],
          [Type.atom("data_model_digest"), Type.bitstring("model-1")],
          [Type.atom("protocol_version"), Type.integer(3)],
          [Type.atom("module"), module],
          [Type.atom("name"), name],
          [Type.atom("params"), params],
          [Type.atom("sub_receipts"), Type.list([])],
          [Type.atom("target"), target],
        ]);

        assert.deepStrictEqual(result, expected);
      });

      it("names neither when the tab follows no identity", () => {
        Hologram.dataLayer = {commandIdentity: () => null};

        const result = Client.buildCommandPayload(command);

        const expected = Type.map([
          [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
          [
            Type.bitstring("instance_token"),
            Type.bitstring("test-instance-token"),
          ],
          [Type.atom("module"), module],
          [Type.atom("name"), name],
          [Type.atom("params"), params],
          [Type.atom("sub_receipts"), Type.list([])],
          [Type.atom("target"), target],
        ]);

        assert.deepStrictEqual(result, expected);
      });
    });

    it("throws error when target component is not registered", () => {
      // Don't register the component, so it will not be found

      assert.throws(
        () => Client.buildCommandPayload(command),
        HologramRuntimeError,
        'invalid command target, there is no component with CID: "my_target"',
      );
    });
  });

  describe("buildPageQueryString()", () => {
    it("returns empty string when params map is empty", () => {
      const params = Type.map();
      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "");
    });

    it("returns query string with single atom param", () => {
      const params = Type.map([[Type.atom("status"), Type.atom("pending")]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?status=pending");
    });

    it("returns query string with single integer param", () => {
      const params = Type.map([[Type.atom("user_id"), Type.integer(123)]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?user_id=123");
    });

    it("returns query string with single float param", () => {
      const params = Type.map([[Type.atom("rating"), Type.float(4.5)]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?rating=4.5");
    });

    it("returns query string with single binary string param", () => {
      const params = Type.map([
        [Type.atom("username"), Type.bitstring("bartblast")],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?username=bartblast");
    });

    it("returns query string with multiple params separated by ampersands", () => {
      const params = Type.map([
        [Type.atom("status"), Type.atom("pending")],
        [Type.atom("user_id"), Type.integer(123)],
        [Type.atom("rating"), Type.float(4.5)],
        [Type.atom("username"), Type.bitstring("bartblast")],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(
        result,
        "?status=pending&user_id=123&rating=4.5&username=bartblast",
      );
    });

    it("handles zero integer value", () => {
      const params = Type.map([[Type.atom("count"), Type.integer(0)]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?count=0");
    });

    it("handles zero float value", () => {
      const params = Type.map([[Type.atom("amount"), Type.float(0.0)]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?amount=0");
    });

    it("handles negative zero float value", () => {
      const params = Type.map([[Type.atom("amount"), Type.float(-0)]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?amount=-0");
    });

    it("skips params whose value is nil", () => {
      const params = Type.map([
        [Type.atom("category"), Type.nil()],
        [Type.atom("page"), Type.integer(2)],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?page=2");
    });

    it("returns empty string when every param is nil", () => {
      const params = Type.map([[Type.atom("category"), Type.nil()]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "");
    });

    it("handles empty string value", () => {
      const params = Type.map([[Type.atom("search"), Type.bitstring("")]]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?search=");
    });

    it("handles boolean values (converted to atoms)", () => {
      const params = Type.map([
        [Type.atom("active"), Type.boolean(true)],
        [Type.atom("visible"), Type.boolean(false)],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?active=true&visible=false");
    });

    it("handles params as keyword list", () => {
      const params = Type.keywordList([
        [Type.atom("active"), Type.boolean(true)],
        [Type.atom("visible"), Type.boolean(false)],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?active=true&visible=false");
    });

    it("encodes special characters in param keys", () => {
      const params = Type.map([
        [Type.atom("user name"), Type.bitstring("hello")],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?user%20name=hello");
    });

    it("encodes special characters in param values", () => {
      const params = Type.map([
        [Type.atom("name"), Type.bitstring("hello world")],
      ]);

      const result = Client.buildPageQueryString(params);

      assert.strictEqual(result, "?name=hello%20world");
    });

    it("throws error when param key is not atom", () => {
      const params = Type.map([
        [Type.bitstring("status"), Type.atom("pending")],
      ]);

      assert.throws(
        () => Client.buildPageQueryString(params),
        HologramRuntimeError,
        'invalid param key type (only atom type is allowed), got: "status"',
      );
    });

    it("throws error when param value is tuple", () => {
      const params = Type.map([
        [
          Type.atom("coordinates"),
          Type.tuple([Type.integer(10), Type.integer(20)]),
        ],
      ]);

      assert.throws(
        () => Client.buildPageQueryString(params),
        HologramRuntimeError,
        "invalid param value type (only atom, float, integer and string types are allowed), got: {10, 20}",
      );
    });

    it("throws error when param value is list", () => {
      const params = Type.map([
        [Type.atom("tags"), Type.list([Type.atom("tag1"), Type.atom("tag2")])],
      ]);

      assert.throws(
        () => Client.buildPageQueryString(params),
        HologramRuntimeError,
        "invalid param value type (only atom, float, integer and string types are allowed), got: [:tag1, :tag2]",
      );
    });

    it("throws error when param value is map", () => {
      const params = Type.map([
        [
          Type.atom("metadata"),
          Type.map([[Type.atom("key"), Type.atom("value")]]),
        ],
      ]);

      assert.throws(
        () => Client.buildPageQueryString(params),
        HologramRuntimeError,
        "invalid param value type (only atom, float, integer and string types are allowed), got: %{key: :value}",
      );
    });

    it("throws error when param value is bitstring but not binary", () => {
      const params = Type.map([
        [Type.atom("data"), Type.bitstring([1, 0, 1, 0])],
      ]);

      assert.throws(
        () => Client.buildPageQueryString(params),
        HologramRuntimeError,
        "invalid param value type (only atom, float, integer and string types are allowed), got: <<10::size(4)>>",
      );
    });
  });

  describe("buildPageRequestPayload()", () => {
    let originalDataLayer,
      originalInstanceId,
      originalInstanceToken,
      originalSync;

    beforeEach(() => {
      App.subscriptionReceiptRegistry.entries.clear();

      originalDataLayer = Hologram.dataLayer;

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";

      originalSync = globalThis.Hologram.sync;
    });

    afterEach(() => {
      Hologram.dataLayer = originalDataLayer;
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
      globalThis.Hologram.sync = originalSync;
    });

    it("names the tab's model and protocol version when it has a data layer", () => {
      globalThis.Hologram.sync = {
        dataModelDigest: "model-1",
        protocolVersion: 3,
      };

      const result = Client.buildPageRequestPayload();

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.atom("data_model_digest"), Type.bitstring("model-1")],
        [Type.atom("protocol_version"), Type.integer(3)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("names neither when the tab has no data layer", () => {
      globalThis.Hologram.sync = null;

      const result = Client.buildPageRequestPayload();

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("names the replica while writes of it are queued", () => {
      globalThis.Hologram.sync = null;
      Hologram.dataLayer = {queuedReplicaId: () => "replica-1"};

      const result = Client.buildPageRequestPayload();

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.bitstring("replica_id"), Type.bitstring("replica-1")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("names no replica with nothing queued", () => {
      globalThis.Hologram.sync = null;
      Hologram.dataLayer = {queuedReplicaId: () => null};

      const result = Client.buildPageRequestPayload();

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("says that it is a prefetch's when it is one", () => {
      globalThis.Hologram.sync = null;

      const result = Client.buildPageRequestPayload(true);

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.bitstring("prefetch?"), Type.boolean(true)],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    // Before the tab's first stream opens. The server keeps whatever it granted since.
    it("names no stream when it carries the number of the subscription switch and no last grant", () => {
      globalThis.Hologram.sync = null;

      const result = Client.buildPageRequestPayload(false, 1_001);

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.bitstring("switch_number"), Type.integer(1_001)],
        [Type.bitstring("last_grant_id"), Type.integer(0)],
        [Type.bitstring("stream_handshake_id"), Type.bitstring("")],
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("carries the last grant the tab had heard of when given one", () => {
      globalThis.Hologram.sync = null;

      const result = Client.buildPageRequestPayload(false, 1_001, {
        handshakeId: "test-handshake-id",
        id: 7,
      });

      const expected = Type.map([
        [Type.atom("client_claimed_sub_keys"), Type.list([])],
        [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
        [
          Type.bitstring("instance_token"),
          Type.bitstring("test-instance-token"),
        ],
        [Type.bitstring("switch_number"), Type.integer(1_001)],
        [Type.bitstring("last_grant_id"), Type.integer(7)],
        [
          Type.bitstring("stream_handshake_id"),
          Type.bitstring("test-handshake-id"),
        ],
      ]);

      assert.deepStrictEqual(result, expected);
    });
  });

  describe("connect()", () => {
    let connectionConnectStub, httpTransportRestartPingStub;

    beforeEach(() => {
      connectionConnectStub = sinon.stub(Connection, "connect");
      httpTransportRestartPingStub = sinon.stub(HttpTransport, "restartPing");
    });

    afterEach(() => {
      sinon.restore();
    });

    it("calls Connection.connect() and HttpTransport.restartPing() with sendImmediatePing=false", () => {
      Client.connect(false);

      sinon.assert.calledOnce(connectionConnectStub);
      sinon.assert.calledOnceWithExactly(httpTransportRestartPingStub, false);
    });

    it("calls Connection.connect() and HttpTransport.restartPing() with sendImmediatePing=true", () => {
      Client.connect(true);

      sinon.assert.calledOnce(connectionConnectStub);
      sinon.assert.calledOnceWithExactly(httpTransportRestartPingStub, true);
    });
  });

  describe("settleIdentity()", () => {
    let asking, delays;

    beforeEach(() => {
      delays = Client.IDENTITY_ASK_DELAYS_MS;
      Client.IDENTITY_ASK_DELAYS_MS = [0, 1, 1];
      IdentityTracker.init("5.tag");
      asking = sinon.stub(Client, "fetchIdentityTag");
    });

    afterEach(() => {
      Client.IDENTITY_ASK_DELAYS_MS = delays;
      asking.restore();
    });

    it("takes in a newer answer at once", async () => {
      asking.resolves("6.other");

      await Client.settleIdentity();

      sinon.assert.calledOnce(asking);
      assert.equal(IdentityTracker.tag, "6.other");
    });

    it("keeps the identity an equal answer confirms", async () => {
      const period = IdentityTracker.period;

      asking.resolves("5.tag");

      await Client.settleIdentity();

      sinon.assert.calledOnce(asking);
      assert.equal(IdentityTracker.period, period);
    });

    // Two changes made at one moment: the cookie this browser holds decides.
    it("takes in a tied answer at once", async () => {
      asking.resolves("5.other");

      await Client.settleIdentity();

      sinon.assert.calledOnce(asking);
      assert.equal(IdentityTracker.tag, "5.other");
    });

    it("takes in the answer for a session that was cleared at once", async () => {
      asking.resolves("none.other");

      await Client.settleIdentity();

      sinon.assert.calledOnce(asking);
      assert.equal(IdentityTracker.tag, "none.other");
    });

    // The cookie of a login whose response is still on its way.
    it("asks again while the answer is older", async () => {
      asking.onFirstCall().resolves("4.other");
      asking.onSecondCall().resolves("5.tag");

      await Client.settleIdentity();

      sinon.assert.calledTwice(asking);
      assert.equal(IdentityTracker.tag, "5.tag");
    });

    // A login whose response never arrived left the browser with the older cookie.
    it("believes an older answer that doesn't change", async () => {
      asking.resolves("4.other");

      await Client.settleIdentity();

      sinon.assert.calledThrice(asking);
      assert.equal(IdentityTracker.tag, "4.other");
    });

    it("leaves the identity alone when no answer comes", async () => {
      const period = IdentityTracker.period;

      asking.resolves(null);

      await Client.settleIdentity();

      assert.equal(IdentityTracker.tag, "5.tag");
      assert.equal(IdentityTracker.period, period);
    });

    it("asks once for callers that overlap, and both wait for the answer", async () => {
      let answer;

      asking.onFirstCall().returns(
        new Promise((resolve) => {
          answer = resolve;
        }),
      );

      asking.resolves("6.other");

      const settled = [];
      const first = Client.settleIdentity().then(() => settled.push("first"));
      const second = Client.settleIdentity().then(() => settled.push("second"));

      await new Promise((resolve) => setTimeout(resolve, 0));

      assert.deepStrictEqual(settled, []);

      answer("6.other");
      await Promise.all([first, second]);

      sinon.assert.calledOnce(asking);
      assert.equal(IdentityTracker.tag, "6.other");
    });

    // The lookup under way can have been answered before the change the reply came from.
    it("asks once more for a reply that names a tag while it asks", async () => {
      let answer;

      asking.onFirstCall().returns(
        new Promise((resolve) => {
          answer = resolve;
        }),
      );

      asking.resolves("5.other");

      const first = Client.settleIdentity();
      const second = Client.settleIdentity("5.other");

      answer("5.tag");
      await Promise.all([first, second]);

      sinon.assert.calledTwice(asking);
      assert.equal(IdentityTracker.tag, "5.other");
    });

    it("asks no more for a reply that names the tag the answer brought", async () => {
      let answer;

      asking.onFirstCall().returns(
        new Promise((resolve) => {
          answer = resolve;
        }),
      );

      const first = Client.settleIdentity();
      const second = Client.settleIdentity("6.other");

      answer("6.other");
      await Promise.all([first, second]);

      sinon.assert.calledOnce(asking);
    });

    it("asks anew once the last round is over", async () => {
      asking.resolves("6.other");

      await Client.settleIdentity();
      await Client.settleIdentity();

      sinon.assert.calledTwice(asking);
    });
  });

  describe("fetchIdentityTag()", () => {
    afterEach(() => sinon.restore());

    // The answer is only true at the moment it is sent.
    it("asks the identity tag route past the browser's cache", async () => {
      const fetchStub = sinon
        .stub(globalThis, "fetch")
        .resolves({headers: new Headers()});

      await Client.fetchIdentityTag();

      sinon.assert.calledOnceWithExactly(fetchStub, "/hologram/identity-tag", {
        cache: "no-store",
        signal: sinon.match.instanceOf(AbortSignal),
      });
    });

    // A navigation waits on the answer.
    it("answers null when no answer comes in time", async () => {
      const timers = sinon.useFakeTimers();

      sinon
        .stub(globalThis, "fetch")
        .callsFake(
          (_url, {signal}) =>
            new Promise((_resolve, reject) =>
              signal?.addEventListener("abort", () => reject(signal.reason)),
            ),
        );

      const answer = Client.fetchIdentityTag();
      const pending = Symbol("pending");

      await timers.tickAsync(Config.clientFetchTimeoutMs - 1);

      assert.equal(
        await Promise.race([answer, Promise.resolve(pending)]),
        pending,
      );

      await timers.tickAsync(1);

      assert.isNull(await Promise.race([answer, Promise.resolve(pending)]));
    });

    it("answers the tag the response carries", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
      });

      assert.equal(await Client.fetchIdentityTag(), "2.tag-2");
    });

    // Offline, say. No answer says nothing about the identity.
    it("answers null when no answer comes", async () => {
      sinon.stub(globalThis, "fetch").rejects(new TypeError("Failed to fetch"));

      assert.isNull(await Client.fetchIdentityTag());
    });
  });

  describe("fetchPage()", () => {
    let dateNowStub,
      fetchStub,
      onNotPageStub,
      onSuccessStub,
      originalInstanceId,
      originalInstanceToken,
      originalSwitchNumber,
      originalSync;

    const pageModule = Type.alias("MyPage");
    const pagePath = "/my-page";

    const pageDataResponse = (payload) => ({
      headers: new Headers({"hologram-page-data": "true"}),
      ok: true,
      json: sinon.stub().resolves(payload),
    });

    beforeEach(() => {
      onNotPageStub = sinon.stub();
      onSuccessStub = sinon.stub();

      App.subscriptionReceiptRegistry.entries.clear();
      App.subscriptionReceiptRegistry.releaseClaims();

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";

      // The request names the tab's build, read from here. These tests pin a build that has no
      // data model, so there are no sync settings.
      originalSync = globalThis.Hologram.sync;
      globalThis.Hologram.sync = null;

      originalSwitchNumber = Client.switchNumber;
      Client.switchNumber = 1_000;
      dateNowStub = sinon.stub(Date, "now").returns(1_000);

      IdentityTracker.init("1.tag-1");
    });

    afterEach(() => {
      sinon.restore();
      App.subscriptionReceiptRegistry.entries.clear();
      App.subscriptionReceiptRegistry.releaseClaims();
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
      Client.switchNumber = originalSwitchNumber;
      globalThis.Hologram.sync = originalSync;

      IdentityTracker.documentPeriod = null;
      IdentityTracker.period = null;
      IdentityTracker.periods = new Set();
      IdentityTracker.tag = null;
    });

    it("asks for the page at its own address, with a request marked as the client's", async () => {
      fetchStub = sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath: "/my-page?x=1",
      });

      sinon.assert.calledOnce(fetchStub);

      const [url, opts] = fetchStub.firstCall.args;

      assert.equal(url, `${window.location.origin}/my-page?x=1`);
      assert.equal(opts.method, "POST");
      assert.equal(opts.headers["hologram-page-request"], "true");

      // Redirects are for the browser to follow, not this fetch: one followed here would be
      // consumed out of sight.
      assert.equal(opts.redirect, "manual");
    });

    describe("the address a page path leads to", () => {
      const requestedUrl = async (pagePath) => {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });

        sinon.assert.calledOnce(fetchStub);

        return fetchStub.firstCall.args[0];
      };

      beforeEach(() => {
        fetchStub = sinon
          .stub(globalThis, "fetch")
          .resolves(pageDataResponse({type: "page"}));
      });

      it("has no fragment", async () => {
        assert.equal(
          await requestedUrl("/projects/5?tab=files#top"),
          `${window.location.origin}/projects/5?tab=files`,
        );
      });

      it("is spelled as the browser would request it", async () => {
        assert.equal(
          await requestedUrl("/projects/zażółć?tab=a b%26c"),
          `${window.location.origin}/projects/za%C5%BC%C3%B3%C5%82%C4%87?tab=a%20b%26c`,
        );
      });

      // Given alone to fetch, "//projects/5" would name the host "projects".
      it("stays on the page's origin when its pathname starts with two slashes", async () => {
        assert.equal(
          await requestedUrl("/.//projects/5"),
          `${window.location.origin}//projects/5`,
        );
      });

      it("isn't asked when it is on another origin, which ends as something other than a page", async () => {
        const previousClaim = App.subscriptionReceiptRegistry.claim();

        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath: "/\\example.com/my-page",
          previousClaim,
        });

        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(onSuccessStub);
        sinon.assert.calledOnce(onNotPageStub);

        assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
        assert.equal(Client.switchNumber, 1_000);
      });

      it("fails and lets go of the claimed receipts when the browser can't read it", async () => {
        const previousClaim = App.subscriptionReceiptRegistry.claim();

        let error = null;

        try {
          await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
            pagePath: "/\\[x",
            previousClaim,
          });
        } catch (caught) {
          error = caught;
        }

        assert.instanceOf(error, HologramRuntimeError);
        assert.include(error.message, "page fetch failed");

        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(onNotPageStub);

        assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
      });
    });

    it("marks a prefetch in the request and in the payload it answers with", async () => {
      fetchStub = sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      const expectedBody = Serializer.serialize(
        Client.buildPageRequestPayload(true),
        "server",
      );

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        isPrefetch: true,
        pagePath,
      });

      assert.equal(fetchStub.firstCall.args[1].body, expectedBody);
      assert.isTrue(onSuccessStub.firstCall.args[0].isPrefetched);
    });

    it("takes no switch number for a prefetch", async () => {
      sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        isPrefetch: true,
        pagePath,
      });

      assert.equal(Client.switchNumber, 1_000);
    });

    it("numbers each navigation higher than the one before", async () => {
      fetchStub = sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      // The clock moves on, stands still and goes back.
      for (const now of [2_000, 2_000, 1_500]) {
        dateNowStub.returns(now);
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });
      }

      assert.deepStrictEqual(
        fetchStub.args.map(([_url, {body}]) => body),
        [2_000, 2_001, 2_002].map((switchNumber) =>
          Serializer.serialize(
            Client.buildPageRequestPayload(false, switchNumber),
            "server",
          ),
        ),
      );
    });

    it("marks neither for a navigation", async () => {
      fetchStub = sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      const expectedBody = Serializer.serialize(
        Client.buildPageRequestPayload(false, 1_001),
        "server",
      );

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      assert.equal(fetchStub.firstCall.args[1].body, expectedBody);
      assert.notProperty(onSuccessStub.firstCall.args[0], "isPrefetched");
    });

    // A redirect answers by fetching the next page, so whatever the callback goes on to do is part
    // of this call. Without the await a failure there would reject a promise nobody holds.
    it("carries a failure from the success callback to the caller", async () => {
      sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      const failing = async () => {
        throw new HologramRuntimeError("callback failed");
      };

      let thrownError = null;

      try {
        await Client.fetchPage(pageModule, failing, onNotPageStub, {pagePath});
      } catch (error) {
        thrownError = error;
      }

      assert.equal(thrownError?.message, "callback failed");
    });

    it("carries a failure from the not-a-page callback to the caller", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({}),
        ok: true,
      });

      const failing = async () => {
        throw new HologramRuntimeError("callback failed");
      };

      let thrownError = null;

      try {
        await Client.fetchPage(pageModule, onSuccessStub, failing, {pagePath});
      } catch (error) {
        thrownError = error;
      }

      assert.equal(thrownError?.message, "callback failed");
    });

    it("hands over a marked payload", async () => {
      const payload = {pageDigest: "abc", type: "page"};

      fetchStub = sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse(payload));

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      sinon.assert.calledOnceWithExactly(onSuccessStub, payload);
      sinon.assert.notCalled(onNotPageStub);
    });

    it("takes in the identity tag a page response carries", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        ...pageDataResponse({type: "page"}),
        headers: new Headers({
          "hologram-identity-tag": "2.tag-2",
          "hologram-page-data": "true",
        }),
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      assert.equal(IdentityTracker.tag, "2.tag-2");
    });

    // The period starts with the response's own tag, not the one the client knew before it.
    it("stamps a page payload with the identity period its response belongs to", async () => {
      const periodBefore = IdentityTracker.period;

      sinon.stub(globalThis, "fetch").resolves({
        ...pageDataResponse({type: "page"}),
        headers: new Headers({
          "hologram-identity-tag": "2.tag-2",
          "hologram-page-data": "true",
        }),
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      const [payload] = onSuccessStub.firstCall.args;

      assert.equal(payload.identityPeriod, IdentityTracker.period);
      assert.notEqual(payload.identityPeriod, periodBefore);
    });

    // The page's adds and drops were worked out from them, whatever goes into the registry while
    // the page is on its way.
    it("hands over the receipts the request claimed with the payload", async () => {
      const receipt = Type.tuple([
        Type.atom("room_a"),
        Type.bitstring("layout"),
        Type.bitstring("token-a"),
      ]);

      App.subscriptionReceiptRegistry.merge(Type.list([receipt]), Type.list());

      sinon.stub(globalThis, "fetch").callsFake(async () => {
        App.subscriptionReceiptRegistry.entries.clear();

        return pageDataResponse({type: "page"});
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      const [payload] = onSuccessStub.firstCall.args;

      assert.deepStrictEqual(Array.from(payload.claimedSubReceipts), [
        [encodedSubscriptionReceiptKey(Type.atom("room_a"), "layout"), receipt],
      ]);
    });

    // So that what the live connection sends before the page mounts goes into them too.
    it("keeps the claimed receipts among the registry's claims", async () => {
      sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "page"}));

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      const [payload] = onSuccessStub.firstCall.args;

      assert.isTrue(
        App.subscriptionReceiptRegistry.claims.has(payload.claimedSubReceipts),
      );
    });

    describe("telling the last grant the tab had heard of", () => {
      const lastGrant = {handshakeId: "test-handshake-id", id: 7};

      const sentBody = () => globalThis.fetch.lastCall.args[1].body;

      beforeEach(() => {
        App.subscriptionReceiptRegistry.startStream("test-handshake-id");
        App.subscriptionReceiptRegistry.lastGrantId = 7;

        sinon
          .stub(globalThis, "fetch")
          .resolves(pageDataResponse({type: "page"}));
      });

      afterEach(() => {
        App.subscriptionReceiptRegistry.lastGrantId = 0;
        App.subscriptionReceiptRegistry.streamHandshakeId = null;
      });

      it("sends the current one", async () => {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });

        assert.equal(
          sentBody(),
          Serializer.serialize(
            Client.buildPageRequestPayload(false, 1_001, lastGrant),
            "server",
          ),
        );
      });

      it("sends none with a prefetch", async () => {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          isPrefetch: true,
          pagePath,
        });

        assert.equal(
          sentBody(),
          Serializer.serialize(Client.buildPageRequestPayload(true), "server"),
        );
      });

      it("sends the one of the earlier request whose navigation it goes on with", async () => {
        const previousClaim = App.subscriptionReceiptRegistry.claim();
        App.subscriptionReceiptRegistry.lastGrantId = 9;

        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
          previousClaim,
        });

        assert.equal(
          sentBody(),
          Serializer.serialize(
            Client.buildPageRequestPayload(false, 1_001, lastGrant),
            "server",
          ),
        );

        assert.isFalse(
          App.subscriptionReceiptRegistry.claims.has(previousClaim),
        );
      });
    });

    it("lets go of the claimed receipts when the answer isn't a page", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({}),
        ok: true,
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
    });

    it("lets go of the claimed receipts when the request fails", async () => {
      sinon.stub(globalThis, "fetch").rejects(new TypeError("Failed to fetch"));

      try {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });
      } catch {
        // Thrown on as a page fetch failure.
      }

      assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
    });

    // Its tag is older than the change the stream reported while it was on its way.
    describe("for a response no newer than what the client knows", () => {
      let settling;

      beforeEach(() => {
        IdentityTracker.observe("2.tag-2");

        settling = sinon.stub(Client, "settleIdentity").resolves();

        sinon.stub(globalThis, "fetch").resolves({
          ...pageDataResponse({type: "page"}),
          headers: new Headers({
            "hologram-identity-tag": "1.tag-1",
            "hologram-page-data": "true",
          }),
        });
      });

      it("marks the page as not of the current identity", async () => {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });

        assert.equal(
          onSuccessStub.firstCall.args[0].identityPeriod,
          IdentityTracker.SUPERSEDED,
        );

        assert.equal(IdentityTracker.tag, "2.tag-2");
      });

      it("asks the server who is signed in", async () => {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });

        sinon.assert.calledOnce(settling);
      });
    });

    // A redirect names where it leads and not what it answered, and a stale one is asked for again.
    it("records on the payload which page was asked for", async () => {
      sinon
        .stub(globalThis, "fetch")
        .resolves(pageDataResponse({type: "redirect"}));

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      assert.strictEqual(
        onSuccessStub.firstCall.args[0].fetchedPage,
        pageModule,
      );
    });

    // A page's middleware or init/3 can log the user in or out and answer with something other than
    // a page.
    it("takes in the identity tag of a response that is not a page", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
        ok: false,
        status: 403,
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      assert.equal(IdentityTracker.tag, "2.tag-2");
      sinon.assert.calledOnce(onNotPageStub);
    });

    // A page's mount follows another user and then opens a stream for the new page's receipts, and
    // a prefetched page isn't on screen.
    it("leaves the stream to the page", async () => {
      const originalDataLayer = Hologram.dataLayer;
      const catchingUp = sinon.spy();

      Hologram.dataLayer = {
        catchUpIdentity: catchingUp,
        queuedReplicaId: () => null,
      };

      sinon.stub(globalThis, "fetch").resolves({
        ...pageDataResponse({type: "page"}),
        headers: new Headers({
          "hologram-identity-tag": "2.tag-2",
          "hologram-page-data": "true",
        }),
      });

      try {
        await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
          pagePath,
        });
      } finally {
        Hologram.dataLayer = originalDataLayer;
      }

      sinon.assert.notCalled(catchingUp);
    });

    // A page's middleware or init/3 can answer with any status it likes, a plain 200 included, so
    // the marker rather than the status is what says an answer describes a page.
    it("treats an unmarked success as something other than a page", async () => {
      fetchStub = sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({}),
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      sinon.assert.calledOnce(onNotPageStub);
      sinon.assert.notCalled(onSuccessStub);
    });

    it("treats a denied response as something other than a page", async () => {
      fetchStub = sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers(),
        ok: false,
        status: 403,
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      sinon.assert.calledOnce(onNotPageStub);
      sinon.assert.notCalled(onSuccessStub);
    });

    // An opaque redirect carries no headers at all, which is the shape a redirect takes when the
    // fetch is told not to follow it.
    it("treats an opaque redirect as something other than a page", async () => {
      fetchStub = sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers(),
        ok: false,
        status: 0,
        type: "opaqueredirect",
      });

      await Client.fetchPage(pageModule, onSuccessStub, onNotPageStub, {
        pagePath,
      });

      sinon.assert.calledOnce(onNotPageStub);
      sinon.assert.notCalled(onSuccessStub);
    });
  });

  describe("sendSyncOps()", () => {
    const OPS = [["release", "my_key"]];
    const REQUEST = {number: 3, replaces: [1, 2]};

    let fetching,
      originalDataLayer,
      originalHologram,
      originalInstanceId,
      originalInstanceToken;

    beforeEach(() => {
      originalHologram = globalThis.Hologram;
      globalThis.Hologram = {csrfToken: "test-csrf-token-123"};

      originalDataLayer = Hologram.dataLayer;
      Hologram.dataLayer = {catchUpIdentity: sinon.spy()};

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";

      fetching = sinon
        .stub(globalThis, "fetch")
        .resolves(new Response(null, {status: 204}));
    });

    afterEach(() => {
      sinon.restore();

      globalThis.Hologram = originalHologram;
      Hologram.dataLayer = originalDataLayer;
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;

      IdentityTracker.documentPeriod = null;
      IdentityTracker.period = null;
      IdentityTracker.periods = new Set();
      IdentityTracker.tag = null;
    });

    it("posts the ops under the token with its number and the ones it replaces, and answers the reply's status", async () => {
      const status = await Client.sendSyncOps("my_token", REQUEST, OPS);

      assert.equal(status, 204);

      const [url, opts] = fetching.firstCall.args;

      assert.equal(url, "/hologram/sync");
      assert.equal(opts.method, "POST");

      assert.deepStrictEqual(opts.headers, {
        "X-Csrf-Token": "test-csrf-token-123",
      });

      assert.instanceOf(opts.body, Uint8Array);

      assert.deepStrictEqual(JSON.parse(new TextDecoder().decode(opts.body)), {
        instance_id: "test-instance-id",
        instance_token: "test-instance-token",
        number: 3,
        ops: OPS,
        replaces: [1, 2],
        token: "my_token",
      });
    });

    it("spells half of a surrogate pair as its bytes are", async () => {
      await Client.sendSyncOps("my_token", REQUEST, [["release", "\ud800"]]);

      const body = new TextDecoder().decode(fetching.firstCall.args[1].body);

      assert.deepStrictEqual(JSON.parse(body).ops, [["release", "\ufffd"]]);
    });

    it("answers the status of a reply that refused it", async () => {
      fetching.resolves(new Response(null, {status: 403}));

      assert.equal(await Client.sendSyncOps("my_token", REQUEST, OPS), 403);
    });

    it("answers null when no reply came", async () => {
      fetching.rejects(new TypeError("offline"));

      assert.isNull(await Client.sendSyncOps("my_token", REQUEST, OPS));
      sinon.assert.notCalled(Hologram.dataLayer.catchUpIdentity);
    });

    it("gives up on a reply that doesn't come", async () => {
      const clock = sinon.useFakeTimers();

      fetching.callsFake(
        (_url, {signal}) =>
          new Promise((_resolve, reject) => {
            signal.addEventListener("abort", () => reject(new Error()));
          }),
      );

      const answering = Client.sendSyncOps("my_token", REQUEST, OPS);
      const {signal} = fetching.firstCall.args[1];

      await clock.tickAsync(Config.writeTimeoutMs - 1);
      assert.isFalse(signal.aborted);

      await clock.tickAsync(1);
      assert.isNull(await answering);
    });

    it("takes in the identity the reply names, and checks the stream against it", async () => {
      IdentityTracker.init("1.tag-1");

      fetching.resolves(
        new Response(null, {
          headers: {[IdentityTracker.HEADER]: "2.tag-2"},
          status: 204,
        }),
      );

      await Client.sendSyncOps("my_token", REQUEST, OPS);

      assert.equal(IdentityTracker.tag, "2.tag-2");
      sinon.assert.calledOnce(Hologram.dataLayer.catchUpIdentity);
    });

    it("sends the seal of the user the page acts for", async () => {
      globalThis.Hologram.pageUserSeal = "seal-1";

      await Client.sendSyncOps("my_token", REQUEST, OPS);

      assert.deepStrictEqual(fetching.firstCall.args[1].headers, {
        "X-Csrf-Token": "test-csrf-token-123",
        "X-Hologram-User-Seal": "seal-1",
      });
    });

    describe("refused after the browser moved to another session", () => {
      let reattachStub, reloadStub;

      beforeEach(() => {
        globalThis.Hologram.pageUserSeal = "seal-1";
        reattachStub = sinon.stub(Sse, "reattach").resolves(true);
        reloadStub = sinon.stub(BrowserLocation, "reload");
      });

      it("reattaches the stream, takes the session's token and answers null, so that it's asked again", async () => {
        fetching.resolves(
          new Response(null, {
            headers: {"hologram-csrf-token": "token-2"},
            status: 403,
          }),
        );

        assert.isNull(await Client.sendSyncOps("my_token", REQUEST, OPS));

        sinon.assert.calledOnce(reattachStub);
        sinon.assert.calledOnce(fetching);
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
        sinon.assert.notCalled(reloadStub);
      });

      it("answers null only once the stream has reattached", async () => {
        let reattached;

        reattachStub.returns(new Promise((resolve) => (reattached = resolve)));

        fetching.resolves(
          new Response(null, {
            headers: {"hologram-csrf-token": "token-2"},
            status: 403,
          }),
        );

        let answered = false;

        const answering = Client.sendSyncOps("my_token", REQUEST, OPS).then(
          (status) => {
            answered = true;
            return status;
          },
        );

        await waitForEventLoop();
        assert.isFalse(answered);

        reattached(true);
        assert.isNull(await answering);
      });

      it("takes in the refusal's identity before it recovers", async () => {
        IdentityTracker.init("1.tag-1");

        fetching.resolves(
          new Response(null, {
            headers: {
              "hologram-csrf-token": "token-2",
              [IdentityTracker.HEADER]: "2.tag-2",
            },
            status: 403,
          }),
        );

        await Client.sendSyncOps("my_token", REQUEST, OPS);

        assert.equal(IdentityTracker.tag, "2.tag-2");
        sinon.assert.calledOnce(Hologram.dataLayer.catchUpIdentity);

        assert.isTrue(
          Hologram.dataLayer.catchUpIdentity.firstCall.calledBefore(
            reattachStub.firstCall,
          ),
        );
      });

      it("reloads the page and answers null when the browser moved to another user", async () => {
        fetching.resolves(
          new Response(null, {
            headers: {"hologram-user-changed": "true"},
            status: 403,
          }),
        );

        assert.isNull(await Client.sendSyncOps("my_token", REQUEST, OPS));

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(reattachStub);
        assert.equal(globalThis.Hologram.csrfToken, "test-csrf-token-123");
      });

      // The refusal is about the seal the request went with, not the one the page holds now: the
      // request is asked again with it (see LazyQueries).
      it("answers null without reloading when the page holds another seal than the request went with", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        fetching.callsFake(async () => {
          globalThis.Hologram.pageUserSeal = "seal-2";

          return new Response(null, {
            headers: {"hologram-user-changed": "true"},
            status: 403,
          });
        });

        assert.isNull(await Client.sendSyncOps("my_token", REQUEST, OPS));

        sinon.assert.notCalled(reloadStub);
        sinon.assert.notCalled(reattachStub);
      });

      it("answers the status of a refusal with no token to recover with", async () => {
        fetching.resolves(new Response(null, {status: 403}));

        assert.equal(await Client.sendSyncOps("my_token", REQUEST, OPS), 403);

        sinon.assert.notCalled(reattachStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("doesn't reattach again when another recovery took a token since it was sent", async () => {
        let reattached;

        reattachStub.returns(new Promise((resolve) => (reattached = resolve)));

        fetching.resolves(
          new Response(null, {
            headers: {"hologram-csrf-token": "token-2"},
            status: 403,
          }),
        );

        const first = Client.sendSyncOps("my_token", REQUEST, OPS);
        const second = Client.sendSyncOps("my_token", REQUEST, OPS);
        await waitForEventLoop();

        reattached(true);

        assert.isNull(await first);
        assert.isNull(await second);
        sinon.assert.calledOnce(reattachStub);
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
      });
    });
  });

  describe("takeRefusal()", () => {
    let originalDataLayer, originalHologram, reattachStub, reloadStub;

    const refused = (headers = {}, status = 403) =>
      new Response(null, {headers, status});

    beforeEach(() => {
      originalHologram = globalThis.Hologram;
      globalThis.Hologram = {csrfToken: "token-1", pageUserSeal: "seal-1"};

      originalDataLayer = Hologram.dataLayer;
      Hologram.dataLayer = {catchUpIdentity: sinon.spy()};

      reattachStub = sinon.stub(Sse, "reattach").resolves(true);
      reloadStub = sinon.stub(BrowserLocation, "reload");
    });

    afterEach(() => {
      sinon.restore();

      globalThis.Hologram = originalHologram;
      Hologram.dataLayer = originalDataLayer;

      IdentityTracker.documentPeriod = null;
      IdentityTracker.period = null;
      IdentityTracker.periods = new Set();
      IdentityTracker.tag = null;
    });

    it("reattaches the stream, takes the session's token and answers resend", async () => {
      const outcome = await Client.takeRefusal(
        refused({"hologram-csrf-token": "token-2"}),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "resend");
      sinon.assert.calledOnce(reattachStub);
      assert.equal(globalThis.Hologram.csrfToken, "token-2");
      sinon.assert.notCalled(reloadStub);
    });

    it("answers resend only once the stream has reattached", async () => {
      let reattached;

      reattachStub.returns(new Promise((resolve) => (reattached = resolve)));

      let answered = false;

      const answering = Client.takeRefusal(
        refused({"hologram-csrf-token": "token-2"}),
        "token-1",
        true,
        "seal-1",
      ).then((outcome) => {
        answered = true;
        return outcome;
      });

      await waitForEventLoop();
      assert.isFalse(answered);

      reattached(true);
      assert.equal(await answering, "resend");
    });

    it("takes in the refusal's identity before it recovers", async () => {
      IdentityTracker.init("1.tag-1");

      await Client.takeRefusal(
        refused({
          "hologram-csrf-token": "token-2",
          [IdentityTracker.HEADER]: "2.tag-2",
        }),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(IdentityTracker.tag, "2.tag-2");
      sinon.assert.calledOnce(Hologram.dataLayer.catchUpIdentity);

      assert.isTrue(
        Hologram.dataLayer.catchUpIdentity.firstCall.calledBefore(
          reattachStub.firstCall,
        ),
      );
    });

    it("takes in the identity of a refusal no newer than what the client knows and recovers without waiting for it to settle", async () => {
      IdentityTracker.init("2.tag-2");

      sinon.stub(Client, "settleIdentity").returns(new Promise(() => {}));

      const outcome = await Client.takeRefusal(
        refused({
          "hologram-csrf-token": "token-2",
          [IdentityTracker.HEADER]: "1.tag-1",
        }),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "resend");
      assert.equal(IdentityTracker.tag, "1.tag-1");
      sinon.assert.calledOnce(Hologram.dataLayer.catchUpIdentity);
      sinon.assert.calledOnce(reattachStub);
    });

    it("reloads the page and answers reloading when the browser moved to another user", async () => {
      const outcome = await Client.takeRefusal(
        refused({"hologram-user-changed": "true"}),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "reloading");
      sinon.assert.calledOnce(reloadStub);
      sinon.assert.notCalled(reattachStub);
      assert.equal(globalThis.Hologram.csrfToken, "token-1");
    });

    it("reloads the page when a request sent again finds the browser moved to another user", async () => {
      const outcome = await Client.takeRefusal(
        refused({"hologram-user-changed": "true"}),
        "token-2",
        false,
        "seal-1",
      );

      assert.equal(outcome, "reloading");
      sinon.assert.calledOnce(reloadStub);
    });

    // The refusal is about the seal the request went with, which can name the same user as the
    // page's, each seal being encrypted anew, or another one.
    it("answers resend without reloading when the page holds another seal than the request went with", async () => {
      globalThis.Hologram.pageUserSeal = "seal-2";

      const outcome = await Client.takeRefusal(
        refused({"hologram-user-changed": "true"}),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "resend");
      sinon.assert.notCalled(reloadStub);
      sinon.assert.notCalled(reattachStub);
      assert.equal(globalThis.Hologram.csrfToken, "token-1");
    });

    it("answers failed for a refusal with no token to recover with", async () => {
      const outcome = await Client.takeRefusal(
        refused(),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "failed");
      sinon.assert.notCalled(reattachStub);
      sinon.assert.notCalled(reloadStub);
    });

    it("answers failed for a refusal with another status", async () => {
      const outcome = await Client.takeRefusal(
        refused({"hologram-csrf-token": "token-2"}, 500),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "failed");
      sinon.assert.notCalled(reattachStub);
    });

    it("answers failed without recovering for the refusal of a request sent again", async () => {
      const outcome = await Client.takeRefusal(
        refused({"hologram-csrf-token": "token-3"}),
        "token-2",
        false,
        "seal-1",
      );

      assert.equal(outcome, "failed");
      sinon.assert.notCalled(reattachStub);
      assert.equal(globalThis.Hologram.csrfToken, "token-1");
    });

    it("answers resend without reattaching when another recovery took a token since it was sent", async () => {
      globalThis.Hologram.csrfToken = "token-2";

      const outcome = await Client.takeRefusal(
        refused({"hologram-csrf-token": "token-2"}),
        "token-1",
        true,
        "seal-1",
      );

      assert.equal(outcome, "resend");
      sinon.assert.notCalled(reattachStub);
    });
  });

  describe("sendCommand()", () => {
    // A reply field holds a term the way the server sends it: serialized, and already parsed along
    // with the rest of the reply.
    const serialized = (term) =>
      JSON.parse(Serializer.serialize(term, "server"));

    let fetchStub,
      schedulePushedActionStub,
      originalHologram,
      originalInstanceId,
      originalInstanceToken,
      originalRegistryEpoch;

    const module = Type.alias("MyComponent");
    const name = Type.atom("my_command");
    const target = Type.bitstring("my_target");

    const params = Type.map([
      [Type.atom("a"), Type.integer(1)],
      [Type.atom("b"), Type.integer(2)],
    ]);

    const command = Type.commandStruct({
      name: name,
      params: params,
      target: target,
    });

    // Asserts that a reply's next action was scheduled for the page of the given epoch, and then its
    // self echo, for the page on screen.
    const assertScheduled = (chunkDigests, epoch) => {
      sinon.assert.calledTwice(schedulePushedActionStub);

      sinon.assert.calledWithExactly(
        schedulePushedActionStub.firstCall,
        Type.actionStruct({name: Type.atom("next_action")}),
        chunkDigests,
        epoch,
        undefined,
        null,
        sinon.match.func,
      );

      sinon.assert.calledWithExactly(
        schedulePushedActionStub.secondCall,
        Type.actionStruct({name: Type.atom("self_echo"), target: target}),
        chunkDigests,
      );
    };

    beforeEach(() => {
      ComponentRegistry.clear();
      App.subscriptionReceiptRegistry.entries.clear();

      const entry = componentRegistryEntryFixture({module: module});
      ComponentRegistry.putEntry(Type.bitstring("my_target"), entry);

      schedulePushedActionStub = sinon.stub(ActionScheduler, "schedulePushed");

      originalHologram = globalThis.Hologram;
      globalThis.Hologram = {csrfToken: "test-csrf-token-123"};

      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      App.instanceId = "test-instance-id";
      App.instanceToken = "test-instance-token";

      // A value another test is unlikely to leave behind, so that the stamp the reply's actions
      // carry is visibly this describe's.
      originalRegistryEpoch = PageEpochs.registryEpoch;
      PageEpochs.registryEpoch = 3;

      IdentityTracker.init("1.tag-1");
    });

    afterEach(() => {
      sinon.restore();
      App.subscriptionReceiptRegistry.entries.clear();
      globalThis.Hologram = originalHologram;
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
      PageEpochs.registryEpoch = originalRegistryEpoch;

      IdentityTracker.documentPeriod = null;
      IdentityTracker.period = null;
      IdentityTracker.periods = new Set();
      IdentityTracker.tag = null;
    });

    it("calls fetch with correct URL, options, and payload including CSRF token", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);

      sinon.assert.calledOnce(fetchStub);
      const [url, options] = fetchStub.firstCall.args;

      assert.equal(url, "/hologram/command");
      assert.equal(options.method, "POST");

      assert.deepStrictEqual(options.headers, {
        "X-Csrf-Token": "test-csrf-token-123",
      });

      assert.instanceOf(options.body, Uint8Array);

      assert.deepStrictEqual(
        new TextDecoder().decode(options.body),
        Serializer.serialize(
          Type.map([
            [Type.atom("instance_id"), Type.bitstring("test-instance-id")],
            [Type.atom("module"), module],
            [Type.atom("name"), name],
            [Type.atom("params"), params],
            [Type.atom("sub_receipts"), Type.list([])],
            [Type.atom("target"), target],
            [
              Type.bitstring("instance_token"),
              Type.bitstring("test-instance-token"),
            ],
          ]),
          "server",
        ),
      );
    });

    it("command succeeds, next action is not nil", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(
            Type.actionStruct({name: Type.atom("dummy_action")}),
          ),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);

      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(
        schedulePushedActionStub,
        Type.actionStruct({name: Type.atom("dummy_action")}),
        [],
        3,
        undefined,
        null,
        sinon.match.func,
      );
    });

    // The reply names the chunks the struct types in its actions need, and no action may run
    // before they are in.
    it("schedules the next action and the self-echoed actions with the reply's chunks", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(
            Type.actionStruct({name: Type.atom("next_action")}),
          ),
          chunks: ["AAAAAAAA", "BBBBBBBB"],
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);
      await waitForEventLoop();

      assertScheduled(["AAAAAAAA", "BBBBBBBB"], 3);
    });

    it("command succeeds, next action is nil", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);

      sinon.assert.notCalled(schedulePushedActionStub);
    });

    it("command fails due to response status code", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: false,
        status: 500,
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      let errorThrown = false;

      try {
        await Client.sendCommand(command);
      } catch (error) {
        errorThrown = true;
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 500");
      }

      assert.isTrue(errorThrown, "Expected HologramRuntimeError to be thrown");

      sinon.assert.notCalled(schedulePushedActionStub);
    });

    it("command fails with the server's text when it goes over one of the server's limits", async () => {
      const text = "the command takes more than the limit of 8000000 bytes";

      sinon.stub(globalThis, "fetch").resolves(
        new Response(text, {
          headers: {"hologram-command-too-large": "true"},
          status: 413,
        }),
      );

      const error = await Client.sendCommand(command).catch((error) => error);

      assert.instanceOf(error, HologramRuntimeError);
      assert.equal(error.message, `command failed: ${text}`);
    });

    it("command fails with the status when a 413 is not the server's own", async () => {
      sinon
        .stub(globalThis, "fetch")
        .resolves(new Response("<html></html>", {status: 413}));

      const error = await Client.sendCommand(command).catch((error) => error);

      assert.instanceOf(error, HologramRuntimeError);
      assert.equal(error.message, "command failed: 413");
    });

    it("takes in the identity tag the reply carries", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      await Client.sendCommand(command);

      assert.equal(IdentityTracker.tag, "2.tag-2");
    });

    it("leaves the identity alone for a reply no newer than what the client knows, and asks the server", async () => {
      IdentityTracker.observe("2.tag-2");

      const settling = sinon.stub(Client, "settleIdentity").resolves();

      fetchStub = sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({"hologram-identity-tag": "1.tag-1"}),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      await Client.sendCommand(command);

      assert.equal(IdentityTracker.tag, "2.tag-2");
      sinon.assert.calledOnceWithExactly(settling, "1.tag-1");
    });

    // A command turned away can still be where the client learns the identity changed.
    it("takes in the identity tag of a reply that failed", async () => {
      sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
        ok: false,
        status: 403,
      });

      let thrownError = null;

      try {
        await Client.sendCommand(command);
      } catch (error) {
        thrownError = error;
      }

      assert.instanceOf(thrownError, HologramRuntimeError);
      assert.equal(IdentityTracker.tag, "2.tag-2");
    });

    // A refusal by the CSRF check is answered according to the user the seal names.
    describe("the seal of the user the page acts for", () => {
      const reply = (headers, {ok = true, status = 200} = {}) => ({
        headers: new Headers(headers),
        ok,
        status,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      it("is sent with the command when the page has one", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";
        fetchStub = sinon.stub(globalThis, "fetch").resolves(reply({}));

        await Client.sendCommand(command);

        assert.deepStrictEqual(fetchStub.firstCall.args[1].headers, {
          "X-Csrf-Token": "test-csrf-token-123",
          "X-Hologram-User-Seal": "seal-1",
        });
      });

      it("is not sent when the page has none", async () => {
        globalThis.Hologram.pageUserSeal = null;
        fetchStub = sinon.stub(globalThis, "fetch").resolves(reply({}));

        await Client.sendCommand(command);

        assert.notProperty(
          fetchStub.firstCall.args[1].headers,
          "X-Hologram-User-Seal",
        );
      });

      // A command that signs a user in leaves the page acting for that user.
      it("is replaced by the one of an accepted reply", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        sinon
          .stub(globalThis, "fetch")
          .resolves(reply({"hologram-user-seal": "seal-2"}));

        await Client.sendCommand(command);

        assert.equal(globalThis.Hologram.pageUserSeal, "seal-2");
      });

      // The tab moved on to a newer identity while the reply was on its way, and the page on screen
      // acts for that one.
      it("is kept for an accepted reply made for an older identity", async () => {
        IdentityTracker.tag = "2.tag-2";
        globalThis.Hologram.pageUserSeal = "seal-2";

        // The reply's older identity would otherwise start a real settlement that outlives the test.
        sinon.stub(Client, "settleIdentity").resolves();

        sinon.stub(globalThis, "fetch").resolves(
          reply({
            "hologram-identity-tag": "1.tag-1",
            "hologram-user-seal": "seal-1",
          }),
        );

        await Client.sendCommand(command);

        assert.equal(globalThis.Hologram.pageUserSeal, "seal-2");
      });

      // A page mounted for another user while the reply's body was on its way, and the page on
      // screen acts for that one.
      it("is kept for an accepted reply whose period ended while its body was on its way", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        let answerBody;

        sinon.stub(globalThis, "fetch").resolves({
          ...reply({"hologram-user-seal": "seal-1"}),
          json: () =>
            new Promise((resolve) => {
              answerBody = resolve;
            }),
        });

        const sending = Client.sendCommand(command);
        await new Promise((resolve) => setTimeout(resolve, 0));

        IdentityTracker.observe("2.tag-2");
        globalThis.Hologram.pageUserSeal = "seal-2";

        answerBody({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        });

        await sending;

        assert.equal(globalThis.Hologram.pageUserSeal, "seal-2");
      });

      // A login kept in a session entry of the app's changes the user without the period moving
      // on, and the page mounted since was answered for a user of its own.
      it("is kept for an accepted reply whose page was left while its body was on its way", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        let answerBody;

        sinon.stub(globalThis, "fetch").resolves({
          ...reply({"hologram-user-seal": "seal-1"}),
          json: () =>
            new Promise((resolve) => {
              answerBody = resolve;
            }),
        });

        const sending = Client.sendCommand(command);
        await new Promise((resolve) => setTimeout(resolve, 0));

        PageEpochs.registryEpoch = 4;
        globalThis.Hologram.pageUserSeal = "seal-2";

        answerBody({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        });

        await sending;

        assert.equal(globalThis.Hologram.pageUserSeal, "seal-2");
      });

      it("is kept for an accepted reply with no seal", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";
        sinon.stub(globalThis, "fetch").resolves(reply({}));

        await Client.sendCommand(command);

        assert.equal(globalThis.Hologram.pageUserSeal, "seal-1");
      });

      // The command didn't run, so the page acts for whom it did before.
      it("is kept for a refused reply", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        sinon
          .stub(globalThis, "fetch")
          .resolves(
            reply({"hologram-user-seal": "seal-2"}, {ok: false, status: 403}),
          );

        let thrownError = null;

        try {
          await Client.sendCommand(command);
        } catch (error) {
          thrownError = error;
        }

        assert.instanceOf(thrownError, HologramRuntimeError);
        assert.equal(globalThis.Hologram.pageUserSeal, "seal-1");
      });
    });

    // The browser moved to another session, which another tab loading at the same time can cause.
    describe("a refusal by the CSRF check", () => {
      const accepted = () => ({
        headers: new Headers(),
        ok: true,
        status: 200,
        json: sinon.stub().resolves({
          action: serialized(
            Type.actionStruct({name: Type.atom("next_action")}),
          ),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      const refused = (headers = {}) => ({
        headers: new Headers(headers),
        ok: false,
        status: 403,
      });

      const sameUser = (token = "token-2", headers = {}) =>
        refused({"hologram-csrf-token": token, ...headers});

      const sendFailure = (promise) =>
        promise.then(
          () => null,
          (error) => error,
        );

      let reattachStub, reloadStub;

      beforeEach(() => {
        globalThis.Hologram.pageUserSeal = "seal-1";
        reattachStub = sinon.stub(Sse, "reattach").resolves(true);
        reloadStub = sinon.stub(BrowserLocation, "reload");
      });

      it("takes the session's token, reattaches the stream and sends the command again with it", async () => {
        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(sameUser());
        fetchStub.onSecondCall().resolves(accepted());

        await Client.sendCommand(command);

        assert.equal(globalThis.Hologram.csrfToken, "token-2");
        sinon.assert.calledOnce(reattachStub);
        sinon.assert.calledTwice(fetchStub);
        assert.isTrue(
          reattachStub.firstCall.calledBefore(fetchStub.secondCall),
        );

        const [first, second] = fetchStub.args.map(([, opts]) => opts);

        assert.instanceOf(second.body, Uint8Array);
        assert.deepStrictEqual(second.body, first.body);

        assert.deepStrictEqual(second.headers, {
          "X-Csrf-Token": "token-2",
          "X-Hologram-User-Seal": "seal-1",
        });

        sinon.assert.calledOnceWithExactly(
          schedulePushedActionStub,
          Type.actionStruct({name: Type.atom("next_action")}),
          [],
          3,
          undefined,
          null,
          sinon.match.func,
        );
      });

      it("sends the command again once the stream has reattached", async () => {
        let reattached;

        reattachStub.returns(new Promise((resolve) => (reattached = resolve)));

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(sameUser());
        fetchStub.onSecondCall().resolves(accepted());

        const sending = Client.sendCommand(command);
        await waitForEventLoop();

        sinon.assert.calledOnce(fetchStub);

        reattached(true);
        await sending;

        sinon.assert.calledTwice(fetchStub);
      });

      // The command fails then at the instance check, as it does without a recovery.
      it("sends the command again when no stream opened", async () => {
        reattachStub.resolves(false);

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(sameUser());
        fetchStub.onSecondCall().resolves(refused());

        const error = await sendFailure(Client.sendCommand(command));

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 403");
        sinon.assert.calledTwice(fetchStub);

        // The token is the session's all the same, so the next command passes the CSRF check once
        // the stream comes back.
        assert.equal(
          fetchStub.secondCall.args[1].headers["X-Csrf-Token"],
          "token-2",
        );

        assert.equal(globalThis.Hologram.csrfToken, "token-2");
      });

      // The server made the token for the session the browser holds, so the refusal names its
      // identity. Until the tracker holds that tag, the handshake and the reply would be turned away.
      it("takes the identity of a refusal no newer than what the client knows without waiting for it to settle", async () => {
        const originalDataLayer = Hologram.dataLayer;
        const catchingUp = sinon.spy();

        Hologram.dataLayer = {
          catchUpIdentity: catchingUp,
          commandIdentity: () => null,
        };

        try {
          IdentityTracker.observe("2.tag-2");

          // Never answers: the recovery doesn't wait for it.
          const settleStub = sinon
            .stub(Client, "settleIdentity")
            .returns(new Promise(() => {}));

          fetchStub = sinon.stub(globalThis, "fetch");

          fetchStub.onFirstCall().resolves(
            sameUser("token-2", {
              [IdentityTracker.HEADER]: "1.tag-1",
              [IdentityTracker.SEAL_HEADER]: "seal-2",
            }),
          );

          fetchStub.onSecondCall().resolves(accepted());

          await Client.sendCommand(command);

          sinon.assert.calledOnceWithExactly(settleStub, "1.tag-1");
          assert.equal(IdentityTracker.tag, "1.tag-1");
          assert.equal(
            IdentityTracker.sealOf(IdentityTracker.period),
            "seal-2",
          );

          sinon.assert.calledOnce(reattachStub);
          sinon.assert.calledTwice(fetchStub);
          sinon.assert.calledTwice(catchingUp);
          sinon.assert.calledOnce(schedulePushedActionStub);
        } finally {
          Hologram.dataLayer = originalDataLayer;
        }
      });

      // A refusal with no token is no proof the browser holds the session it names, so the client
      // asks for the identity to settle instead of taking it.
      it("fails without waiting for the identity of a refusal no newer than what the client knows to settle when the refusal carries no token", async () => {
        IdentityTracker.observe("2.tag-2");

        const settleStub = sinon
          .stub(Client, "settleIdentity")
          .returns(new Promise(() => {}));

        fetchStub = sinon
          .stub(globalThis, "fetch")
          .resolves(refused({[IdentityTracker.HEADER]: "1.tag-1"}));

        const error = await sendFailure(Client.sendCommand(command));

        assert.equal(error.message, "command failed: 403");
        assert.equal(IdentityTracker.tag, "2.tag-2");
        sinon.assert.calledOnceWithExactly(settleStub, "1.tag-1");
        sinon.assert.notCalled(reattachStub);
      });

      it("reloads the page when the browser moved to another user", async () => {
        fetchStub = sinon
          .stub(globalThis, "fetch")
          .resolves(refused({"hologram-user-changed": "true"}));

        await Client.sendCommand(command);

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(reattachStub);
        assert.equal(globalThis.Hologram.csrfToken, "test-csrf-token-123");
      });

      // The refusal is about the seal the command went with, not the one the page holds now, which
      // can name the same user, each seal being encrypted anew, or another one.
      it("sends the command again with the page's seal when the page holds another seal than it went with", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        fetchStub = sinon.stub(globalThis, "fetch");

        fetchStub.onFirstCall().callsFake(async () => {
          globalThis.Hologram.pageUserSeal = "seal-2";

          return refused({"hologram-user-changed": "true"});
        });

        fetchStub.onSecondCall().resolves(accepted());

        await Client.sendCommand(command);

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.notCalled(reloadStub);
        sinon.assert.notCalled(reattachStub);

        assert.equal(
          fetchStub.secondCall.args[1].headers["X-Hologram-User-Seal"],
          "seal-2",
        );
      });

      it("reloads the page when the command sent again with the page's newer seal finds the browser moved to another user", async () => {
        globalThis.Hologram.pageUserSeal = "seal-1";

        fetchStub = sinon.stub(globalThis, "fetch");

        fetchStub.onFirstCall().callsFake(async () => {
          globalThis.Hologram.pageUserSeal = "seal-2";

          return refused({"hologram-user-changed": "true"});
        });

        fetchStub
          .onSecondCall()
          .resolves(refused({"hologram-user-changed": "true"}));

        await Client.sendCommand(command);

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.calledOnce(reloadStub);
      });

      it("reloads the page when the command sent again finds the browser moved to another user", async () => {
        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(sameUser());

        fetchStub
          .onSecondCall()
          .resolves(refused({"hologram-user-changed": "true"}));

        await Client.sendCommand(command);

        sinon.assert.calledOnce(reloadStub);
      });

      it("fails with no token to recover with", async () => {
        fetchStub = sinon.stub(globalThis, "fetch").resolves(refused());

        const error = await sendFailure(Client.sendCommand(command));

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 403");
        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(reattachStub);
        sinon.assert.notCalled(reloadStub);
        assert.equal(globalThis.Hologram.csrfToken, "test-csrf-token-123");
      });

      it("doesn't recover from a refusal with another status", async () => {
        fetchStub = sinon.stub(globalThis, "fetch").resolves({
          ...sameUser(),
          status: 500,
        });

        const error = await sendFailure(Client.sendCommand(command));

        assert.equal(error.message, "command failed: 500");
        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(reattachStub);
      });

      it("sends the command again only once", async () => {
        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(sameUser("token-2"));
        fetchStub.onSecondCall().resolves(sameUser("token-3"));

        const error = await sendFailure(Client.sendCommand(command));

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 403");
        sinon.assert.calledTwice(fetchStub);
        sinon.assert.calledOnce(reattachStub);
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
      });

      it("shares one recovery between refusals that overlap", async () => {
        let reattached;

        reattachStub.returns(new Promise((resolve) => (reattached = resolve)));

        let refuseFirst, refuseSecond;

        fetchStub = sinon.stub(globalThis, "fetch");

        fetchStub
          .onCall(0)
          .returns(new Promise((resolve) => (refuseFirst = resolve)));

        fetchStub
          .onCall(1)
          .returns(new Promise((resolve) => (refuseSecond = resolve)));

        fetchStub.onCall(2).resolves(accepted());
        fetchStub.onCall(3).resolves(accepted());

        const first = Client.sendCommand(command);
        const second = Client.sendCommand(command);

        refuseFirst(sameUser("token-2"));
        await waitForEventLoop();

        refuseSecond(sameUser("token-3"));
        await waitForEventLoop();

        sinon.assert.calledTwice(fetchStub);

        reattached(true);
        await Promise.all([first, second]);

        sinon.assert.calledOnce(reattachStub);
        assert.equal(fetchStub.callCount, 4);

        // The token the first refusal took, which the second one found already changed.
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
        assert.equal(fetchStub.args[2][1].headers["X-Csrf-Token"], "token-2");
        assert.equal(fetchStub.args[3][1].headers["X-Csrf-Token"], "token-2");
      });

      // Sent with the old token, it is refused by the CSRF check rather than the instance check, and
      // waits for the recovery.
      it("takes the token only once the stream has reattached", async () => {
        let reattached, tokenAtReattach;

        reattachStub.callsFake(() => {
          tokenAtReattach = globalThis.Hologram.csrfToken;

          return new Promise((resolve) => (reattached = resolve));
        });

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(sameUser());
        fetchStub.onSecondCall().resolves(accepted());

        const sending = Client.sendCommand(command);
        await waitForEventLoop();

        assert.equal(tokenAtReattach, "test-csrf-token-123");
        assert.equal(globalThis.Hologram.csrfToken, "test-csrf-token-123");

        reattached(true);
        await sending;

        assert.equal(globalThis.Hologram.csrfToken, "token-2");
      });

      it("recovers a command sent while another one's recovery is under way", async () => {
        let reattached;

        reattachStub.returns(new Promise((resolve) => (reattached = resolve)));

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onCall(0).resolves(sameUser("token-2"));
        fetchStub.onCall(1).resolves(sameUser("token-3"));
        fetchStub.onCall(2).resolves(accepted());
        fetchStub.onCall(3).resolves(accepted());

        const first = Client.sendCommand(command);
        await waitForEventLoop();

        const second = Client.sendCommand(command);
        await waitForEventLoop();

        assert.equal(
          fetchStub.args[1][1].headers["X-Csrf-Token"],
          "test-csrf-token-123",
        );

        reattached(true);
        await Promise.all([first, second]);

        sinon.assert.calledOnce(reattachStub);
        assert.equal(fetchStub.callCount, 4);
        assert.equal(fetchStub.args[2][1].headers["X-Csrf-Token"], "token-2");
        assert.equal(fetchStub.args[3][1].headers["X-Csrf-Token"], "token-2");
      });

      // Its reply would otherwise be turned away as made for another identity.
      it("takes its own refusal's identity when another recovery took a token since it was sent", async () => {
        let refuseSecond;

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onCall(0).resolves(sameUser("token-2"));

        fetchStub
          .onCall(1)
          .returns(new Promise((resolve) => (refuseSecond = resolve)));

        fetchStub.onCall(2).resolves(accepted());
        fetchStub.onCall(3).resolves(accepted());

        const first = Client.sendCommand(command);
        const second = Client.sendCommand(command);

        await first;

        IdentityTracker.observe("3.tag-3");

        // Never answers: the command isn't held back by it.
        sinon.stub(Client, "settleIdentity").returns(new Promise(() => {}));

        refuseSecond(sameUser("token-3", {"hologram-identity-tag": "2.tag-2"}));
        await second;

        assert.equal(IdentityTracker.tag, "2.tag-2");
        assert.equal(fetchStub.callCount, 4);
      });

      // The stream may have missed the change the refusal was made under.
      it("checks the stream against the identity the refusal names", async () => {
        const originalDataLayer = Hologram.dataLayer;
        const catchingUp = sinon.spy();

        Hologram.dataLayer = {
          catchUpIdentity: catchingUp,
          commandIdentity: () => null,
        };

        try {
          fetchStub = sinon.stub(globalThis, "fetch");
          fetchStub.onFirstCall().resolves(sameUser());
          fetchStub.onSecondCall().resolves(accepted());

          await Client.sendCommand(command);

          sinon.assert.calledTwice(catchingUp);
        } finally {
          Hologram.dataLayer = originalDataLayer;
        }
      });

      it("sends the command again without reattaching when another recovery took a token since it was sent", async () => {
        let refuseSecond;

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onCall(0).resolves(sameUser("token-2"));

        fetchStub
          .onCall(1)
          .returns(new Promise((resolve) => (refuseSecond = resolve)));

        fetchStub.onCall(2).resolves(accepted());
        fetchStub.onCall(3).resolves(accepted());

        // Sent with the first token, while the other command's refusal is on its way.
        const first = Client.sendCommand(command);
        const second = Client.sendCommand(command);

        await first;

        sinon.assert.calledOnce(reattachStub);

        refuseSecond(sameUser("token-3"));
        await second;

        sinon.assert.calledOnce(reattachStub);
        assert.equal(fetchStub.callCount, 4);
        assert.equal(globalThis.Hologram.csrfToken, "token-2");
        assert.equal(fetchStub.args[3][1].headers["X-Csrf-Token"], "token-2");
      });
    });

    // The stream may have missed the change the reply was made under.
    describe("checking the stream against the identity", () => {
      const reply = (fields = {}) => ({
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
        ...fields,
      });

      let catchingUp, originalDataLayer;

      beforeEach(() => {
        originalDataLayer = Hologram.dataLayer;
        catchingUp = sinon.spy();

        Hologram.dataLayer = {
          catchUpIdentity: catchingUp,
          commandIdentity: () => null,
        };
      });

      afterEach(() => {
        Hologram.dataLayer = originalDataLayer;
      });

      it("checks after taking in the reply's tag", async () => {
        let tagSeen;

        Hologram.dataLayer = {
          catchUpIdentity: () => (tagSeen = IdentityTracker.tag),
          commandIdentity: () => null,
        };

        sinon.stub(globalThis, "fetch").resolves(reply());

        await Client.sendCommand(command);

        assert.equal(tagSeen, "2.tag-2");
      });

      // The new stream's handshake presents the receipts the tab holds.
      it("checks after taking in the receipts the reply adds", async () => {
        const receipt = Type.tuple([
          Type.bitstring("ch1"),
          Type.bitstring("page"),
          Type.bitstring("receipt-1"),
        ]);

        let receiptsSeen;

        Hologram.dataLayer = {
          catchUpIdentity: () =>
            (receiptsSeen = App.subscriptionReceiptRegistry.entries.size),
          commandIdentity: () => null,
        };

        sinon.stub(globalThis, "fetch").resolves(
          reply({
            json: sinon.stub().resolves({
              action: serialized(Type.nil()),
              selfEchoes: serialized(Type.list()),
              status: 1,
              subReceiptAdds: serialized(Type.list([receipt])),
              subReceiptDrops: serialized(Type.list()),
            }),
          }),
        );

        await Client.sendCommand(command);

        assert.equal(receiptsSeen, 1);
      });

      it("checks on a reply that failed the command, before failing", async () => {
        sinon.stub(globalThis, "fetch").resolves(
          reply({
            json: sinon.stub().resolves({
              action: serialized(Type.bitstring("boom")),
              status: 0,
            }),
          }),
        );

        const error = await Client.sendCommand(command).catch((error) => {
          // Caught up by the time the caller hears of the failure.
          sinon.assert.calledOnce(catchingUp);

          return error;
        });

        assert.instanceOf(error, HologramRuntimeError);
      });

      // Turned away because the stream serves the previous user, it names the tag the client
      // already holds.
      it("checks on a reply that was turned away, before failing", async () => {
        IdentityTracker.observe("2.tag-2");

        sinon
          .stub(globalThis, "fetch")
          .resolves(reply({ok: false, status: 403}));

        const error = await Client.sendCommand(command).catch((error) => {
          // Caught up by the time the caller hears of the failure.
          sinon.assert.calledOnce(catchingUp);

          return error;
        });

        assert.instanceOf(error, HologramRuntimeError);
      });

      // The answer can move the identity the client knows.
      it("checks a reply no newer than what the client knows once the server has answered", async () => {
        IdentityTracker.observe("3.tag-3");

        let answer;

        sinon
          .stub(Client, "settleIdentity")
          .returns(new Promise((resolve) => (answer = resolve)));

        sinon.stub(globalThis, "fetch").resolves(reply());

        await Client.sendCommand(command);

        sinon.assert.notCalled(catchingUp);

        answer();
        await Promise.resolve();

        sinon.assert.calledOnce(catchingUp);
      });

      it("runs with no data layer", async () => {
        Hologram.dataLayer = null;

        sinon.stub(globalThis, "fetch").resolves(reply());

        await Client.sendCommand(command);

        assert.equal(IdentityTracker.tag, "2.tag-2");
      });

      it("runs with no data layer once the server has answered", async () => {
        IdentityTracker.observe("3.tag-3");
        Hologram.dataLayer = null;

        const rejections = [];
        const onRejection = (reason) => rejections.push(reason);

        sinon.stub(Client, "settleIdentity").resolves();
        sinon.stub(globalThis, "fetch").resolves(reply());

        process.on("unhandledRejection", onRejection);

        try {
          await Client.sendCommand(command);
          await new Promise((resolve) => setImmediate(resolve));
        } finally {
          process.off("unhandledRejection", onRejection);
        }

        assert.deepStrictEqual(rejections, []);
      });

      // A body cut off mid-transfer, say, after the reply named the new tag.
      it("checks on a reply whose body can't be read", async () => {
        sinon
          .stub(globalThis, "fetch")
          .resolves(reply({json: sinon.stub().rejects(new Error("cut off"))}));

        const error = await Client.sendCommand(command).catch((error) => {
          // Caught up by the time the caller hears of the failure.
          sinon.assert.calledOnce(catchingUp);

          return error;
        });

        assert.instanceOf(error, HologramRuntimeError);
      });
    });

    describe("following the identity the reply names", () => {
      const identity = {
        actorEntityId: "entity-2",
        actorKey: "u2",
        identityTag: "2.tag-2",
        userRow: {put_entity: {"MyApp.User": [{id: "entity-2"}]}},
      };

      const nextAction = Type.actionStruct({name: Type.atom("next_action")});

      const selfEcho = Type.actionStruct({
        name: Type.atom("self_echo"),
        target: target,
      });

      const receipt = Type.tuple([
        Type.bitstring("ch1"),
        Type.bitstring("page"),
        Type.bitstring("receipt-1"),
      ]);

      const stubReply = (fields = {}) =>
        sinon.stub(globalThis, "fetch").resolves({
          headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
          ok: true,
          json: sinon.stub().resolves({
            action: serialized(nextAction),
            selfEchoes: serialized(Type.list([selfEcho])),
            status: 1,
            subReceiptAdds: serialized(Type.list([receipt])),
            subReceiptDrops: serialized(Type.list()),
            ...fields,
          }),
        });

      let catchingUp, following, originalDataLayer, settling, warning;

      beforeEach(() => {
        originalDataLayer = Hologram.dataLayer;

        catchingUp = sinon.spy();
        following = sinon.spy();
        settling = sinon.stub(Client, "settleIdentity").resolves();
        warning = sinon.stub(console, "warn");

        Hologram.dataLayer = {
          catchUpIdentity: catchingUp,
          commandIdentity: () => null,
          followReplyIdentity: following,
        };
      });

      afterEach(() => {
        Hologram.dataLayer = originalDataLayer;
      });

      it("follows it before scheduling the next action and the self echoes", async () => {
        stubReply({identity});

        await Client.sendCommand(command);

        sinon.assert.calledOnceWithExactly(following, identity);
        sinon.assert.calledTwice(schedulePushedActionStub);
        sinon.assert.callOrder(following, schedulePushedActionStub, catchingUp);
        sinon.assert.notCalled(warning);
      });

      // The new stream's handshake presents the receipts the tab holds.
      it("follows it after taking in the receipts the reply adds", async () => {
        let receiptsSeen;

        Hologram.dataLayer.followReplyIdentity = () =>
          (receiptsSeen = App.subscriptionReceiptRegistry.entries.size);

        stubReply({identity});

        await Client.sendCommand(command);

        assert.equal(receiptsSeen, 1);
      });

      it("follows it when the reply pushes nothing", async () => {
        stubReply({
          action: serialized(Type.nil()),
          identity,
          selfEchoes: serialized(Type.list()),
        });

        await Client.sendCommand(command);

        sinon.assert.calledOnceWithExactly(following, identity);
      });

      it("follows nothing when the reply names none", async () => {
        stubReply();

        await Client.sendCommand(command);

        sinon.assert.notCalled(following);
        sinon.assert.calledTwice(schedulePushedActionStub);
      });

      it("runs with no data layer", async () => {
        Hologram.dataLayer = null;

        stubReply();

        await Client.sendCommand(command);

        sinon.assert.calledTwice(schedulePushedActionStub);
        sinon.assert.notCalled(warning);
      });

      // Neither the command nor the reply names an identity, so there is nothing to compare.
      it("keeps what a superseded reply that names none pushes when the command named none", async () => {
        IdentityTracker.observe("3.tag-3");

        stubReply();

        await Client.sendCommand(command);

        sinon.assert.calledTwice(schedulePushedActionStub);
        sinon.assert.notCalled(warning);
      });

      describe("other than the latest one", () => {
        const assertDropped = () => {
          sinon.assert.notCalled(following);
          sinon.assert.notCalled(schedulePushedActionStub);

          sinon.assert.calledOnceWithExactly(
            warning,
            "Hologram: dropped the actions of a command's reply that was made for another identity than the latest one:",
            ":my_command",
          );

          assert.equal(App.subscriptionReceiptRegistry.entries.size, 0);
        };

        it("drops what a superseded reply pushes and the receipts it adds", async () => {
          IdentityTracker.observe("3.tag-3");

          stubReply({identity});

          await Client.sendCommand(command);
          await waitForEventLoop();

          assertDropped();
          sinon.assert.calledOnceWithExactly(settling, "2.tag-2");
          sinon.assert.calledOnce(catchingUp);
        });

        // The header named the latest identity, and another one came before the body did.
        it("drops what a reply overtaken before its body pushes and the receipts it adds", async () => {
          const response = await stubReply({identity})();
          const reply = await response.json();

          response.json = async () => {
            IdentityTracker.observe("3.tag-3");
            return reply;
          };

          await Client.sendCommand(command);

          assertDropped();
          sinon.assert.calledOnce(catchingUp);
        });

        it("drops self echoes with no next action", async () => {
          IdentityTracker.observe("3.tag-3");

          stubReply({action: serialized(Type.nil()), identity});

          await Client.sendCommand(command);

          assertDropped();
        });

        it("drops the next action with no self echoes", async () => {
          IdentityTracker.observe("3.tag-3");

          stubReply({identity, selfEchoes: serialized(Type.list())});

          await Client.sendCommand(command);

          assertDropped();
        });

        it("warns of nothing when the reply pushes nothing", async () => {
          IdentityTracker.observe("3.tag-3");

          stubReply({
            action: serialized(Type.nil()),
            identity,
            selfEchoes: serialized(Type.list()),
          });

          await Client.sendCommand(command);

          sinon.assert.notCalled(following);
          sinon.assert.notCalled(warning);
        });

        // The page goes on acting for the user it acted for, so a later refusal by the CSRF check
        // is answered for that user.
        it("keeps the seal of the user the page acts for", async () => {
          IdentityTracker.observe("3.tag-3");
          globalThis.Hologram.pageUserSeal = "seal-1";

          const fetchStub = stubReply({identity});
          const response = await fetchStub();

          response.headers.set("hologram-user-seal", "seal-2");

          await Client.sendCommand(command);

          assertDropped();
          assert.equal(globalThis.Hologram.pageUserSeal, "seal-1");
        });

        describe("when the reply names none", () => {
          beforeEach(() => {
            Hologram.dataLayer.commandIdentity = () => ({
              dataModelDigest: "model-1",
              identityTag: "1.tag-1",
              protocolVersion: 3,
            });
          });

          const stubUnnamedReply = ({moved, ...fields}) => {
            const response = {
              headers: new Headers({"hologram-identity-tag": "1.tag-1"}),
              ok: true,
              json: sinon.stub().resolves({
                action: serialized(nextAction),
                selfEchoes: serialized(Type.list([selfEcho])),
                status: 1,
                subReceiptAdds: serialized(Type.list([receipt])),
                subReceiptDrops: serialized(Type.list()),
                ...fields,
              }),
            };

            // The tab moves after the command is sent, as the stream can move it.
            sinon.stub(globalThis, "fetch").callsFake(async () => {
              if (moved) {
                IdentityTracker.observe("2.tag-2");

                Hologram.dataLayer.commandIdentity = () => ({
                  dataModelDigest: "model-1",
                  identityTag: "2.tag-2",
                  protocolVersion: 3,
                });
              }

              return response;
            });
          };

          it("drops what it pushes and the receipts it adds", async () => {
            stubUnnamedReply({moved: true});

            await Client.sendCommand(command);
            await waitForEventLoop();

            assertDropped();
            sinon.assert.calledOnceWithExactly(settling, "1.tag-1");
            sinon.assert.calledOnce(catchingUp);
          });

          it("drops self echoes with no next action", async () => {
            stubUnnamedReply({moved: true, action: serialized(Type.nil())});

            await Client.sendCommand(command);

            assertDropped();
          });

          it("drops the next action with no self echoes", async () => {
            stubUnnamedReply({
              moved: true,
              selfEchoes: serialized(Type.list()),
            });

            await Client.sendCommand(command);

            assertDropped();
          });

          it("warns of nothing when the reply pushes nothing", async () => {
            stubUnnamedReply({
              moved: true,
              action: serialized(Type.nil()),
              selfEchoes: serialized(Type.list()),
            });

            await Client.sendCommand(command);

            sinon.assert.notCalled(schedulePushedActionStub);
            sinon.assert.notCalled(warning);
          });

          it("keeps what it pushes when the tab didn't move", async () => {
            stubUnnamedReply({moved: false});

            await Client.sendCommand(command);

            sinon.assert.calledTwice(schedulePushedActionStub);
            sinon.assert.notCalled(following);
            sinon.assert.notCalled(warning);
          });
        });
      });
    });

    it("command fails due to result status code", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: "error message from server command handler",
          status: 0,
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      let errorThrown = false;

      try {
        await Client.sendCommand(command);
      } catch (error) {
        errorThrown = true;
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(
          error.message,
          "command failed: error message from server command handler",
        );
      }

      assert.isTrue(errorThrown, "Expected HologramRuntimeError to be thrown");

      sinon.assert.notCalled(schedulePushedActionStub);
    });

    it("resolves a native object held only by the command in the reply's action", async () => {
      // Only the command holds the ref: the reply is serialized here, and the test gets the promise.
      const sending = (() => {
        const params = Type.map([
          [Type.atom("value"), ERTS.registerNativeObject({a: 1})],
        ]);

        const action = serialized(
          Type.actionStruct({name: Type.atom("my_action"), params, target}),
        );

        fetchStub = sinon.stub(globalThis, "fetch").callsFake(async () => {
          await collectGarbage();

          return {
            headers: new Headers(),
            ok: true,
            json: async () => ({
              action,
              selfEchoes: serialized(Type.list()),
              status: 1,
              subReceiptAdds: serialized(Type.list()),
              subReceiptDrops: serialized(Type.list()),
            }),
          };
        });

        return Client.sendCommand(Type.commandStruct({name, params, target}));
      })();

      await sending;
      await collectGarbage();

      const [action] = schedulePushedActionStub.firstCall.args;

      const params = action.data[Type.encodeMapKey(Type.atom("params"))][1];
      const ref = params.data[Type.encodeMapKey(Type.atom("value"))][1];

      assert.deepStrictEqual(ERTS.nativeObjectRegistry.get(ref), {a: 1});
    });

    describe("holding the command until its reply is read", () => {
      const accepted = () => ({
        headers: new Headers(),
        ok: true,
        status: 200,
        json: async () => ({
          action: serialized(
            Type.actionStruct({name: Type.atom("next_action")}),
          ),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      const heldCommands = () =>
        [...Client.sentCommands].map(({command}) => command);

      it("holds it while the request is out and until the reply's action is scheduled", async () => {
        let reply;

        fetchStub = sinon
          .stub(globalThis, "fetch")
          .returns(new Promise((resolve) => (reply = resolve)));

        let heldWhenScheduled;

        schedulePushedActionStub.callsFake(() => {
          heldWhenScheduled = heldCommands();
        });

        const sending = Client.sendCommand(command);
        await waitForEventLoop();

        assert.deepStrictEqual(heldCommands(), [command]);

        reply(accepted());
        await sending;

        assert.deepStrictEqual(heldWhenScheduled, [command]);
        assert.deepStrictEqual(heldCommands(), []);
      });

      it("lets go of it after a failed request", async () => {
        let heldDuringRequest;

        fetchStub = sinon.stub(globalThis, "fetch").callsFake(async () => {
          heldDuringRequest = heldCommands();
          throw new TypeError("Failed to fetch");
        });

        const error = await Client.sendCommand(command).catch((error) => error);

        assert.instanceOf(error, HologramRuntimeError);
        assert.deepStrictEqual(heldDuringRequest, [command]);
        assert.deepStrictEqual(heldCommands(), []);
      });

      it("holds it through a resend", async () => {
        const heldDuringRequests = [];
        let heldDuringRecovery;

        sinon.stub(Sse, "reattach").callsFake(async () => {
          heldDuringRecovery = heldCommands();
          return true;
        });

        fetchStub = sinon.stub(globalThis, "fetch").callsFake(async () => {
          heldDuringRequests.push(heldCommands());

          return heldDuringRequests.length === 1
            ? {
                headers: new Headers({"hologram-csrf-token": "token-2"}),
                ok: false,
                status: 403,
              }
            : accepted();
        });

        await Client.sendCommand(command);

        assert.deepStrictEqual(heldDuringRequests, [[command], [command]]);
        assert.deepStrictEqual(heldDuringRecovery, [command]);
        assert.deepStrictEqual(heldCommands(), []);
      });

      it("holds one sent twice at once until both are settled", async () => {
        const replies = [];

        fetchStub = sinon
          .stub(globalThis, "fetch")
          .callsFake(() => new Promise((resolve) => replies.push(resolve)));

        const first = Client.sendCommand(command);
        const second = Client.sendCommand(command);

        replies[0](accepted());
        await first;

        assert.deepStrictEqual(heldCommands(), [command]);

        replies[1](accepted());
        await second;

        assert.deepStrictEqual(heldCommands(), []);
      });
    });

    describe("keeping the command on the list of the replies its page waits for", () => {
      const epoch = 3;

      const replyWith = (fields = {}, responseFields = {}) => ({
        headers: new Headers(),
        ok: true,
        status: 200,
        json: async () => ({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
          ...fields,
        }),
        ...responseFields,
      });

      const withAction = {
        action: serialized(Type.actionStruct({name: Type.atom("next_action")})),
      };

      const refusal = () => ({
        headers: new Headers({"hologram-csrf-token": "token-2"}),
        ok: false,
        status: 403,
      });

      const entries = () => AwaitedReplies.list(epoch);

      const stubFetch = (...responses) => {
        fetchStub = sinon.stub(globalThis, "fetch");

        responses.forEach((response, index) =>
          fetchStub.onCall(index).callsFake(async () => {
            assert.deepStrictEqual(entries(), [{command: "my_command"}]);

            return response;
          }),
        );
      };

      const send = () => Client.sendCommand(command).catch((error) => error);

      const assertKeptAsFailed = () => {
        assert.equal(entries().length, 1);
        assert.equal(entries()[0].command, "my_command");
        assert.isNumber(entries()[0].failedAt);
      };

      it("is by the epoch it is given", async () => {
        sinon.stub(globalThis, "fetch").returns(new Promise(() => {}));

        Client.sendCommand(command, 7);

        assert.deepStrictEqual(AwaitedReplies.list(7), [
          {command: "my_command"},
        ]);

        assert.deepStrictEqual(entries(), []);
      });

      it("ends once a reply with no action is taken in", async () => {
        stubFetch(replyWith());

        assert.isUndefined(await send());
        assert.deepStrictEqual(entries(), []);
      });

      // The cases below build their responses inside the tests: Node loads its fetch code with the
      // first Headers or Response, and loading it while the test files load, before tabs_test.mjs
      // warms up the BroadcastChannel, breaks the channel for the whole run.
      for (const [description, buildResponse] of [
        ["a reply", () => replyWith(withAction)],
        [
          "an error status that carries a reply",
          () =>
            replyWith(withAction, {
              headers: new Headers({"hologram-command-reply": "true"}),
              ok: false,
              status: 422,
            }),
        ],
      ]) {
        it(`ends only once the action of ${description} is scheduled`, async () => {
          stubFetch(buildResponse());

          await send();

          sinon.assert.calledOnce(schedulePushedActionStub);
          assert.deepStrictEqual(entries(), [{command: "my_command"}]);

          const onScheduled = schedulePushedActionStub.firstCall.args[5];
          onScheduled();

          assert.deepStrictEqual(entries(), []);
        });
      }

      it("ends when the reply's action can't be scheduled", async () => {
        stubFetch(replyWith(withAction));
        schedulePushedActionStub.throws(new Error("not scheduled"));

        assert.instanceOf(await send(), HologramRuntimeError);
        assert.deepStrictEqual(entries(), []);
      });

      for (const [description, buildResponse] of [
        [
          "the command raised",
          () =>
            replyWith({action: serialized(Type.bitstring("boom")), status: 0}),
        ],
        [
          "the reply has an error status",
          () => new Response("", {status: 500}),
        ],
        [
          "the command goes over one of the server's limits",
          () =>
            new Response("too large", {
              headers: {"hologram-command-too-large": "true"},
              status: 413,
            }),
        ],
        [
          "the reply can't be deserialized",
          () => replyWith({action: ["invalid"]}),
        ],
        [
          "the reply isn't JSON",
          () => new Response("<html></html>", {status: 200}),
        ],
      ]) {
        it(`ends when ${description}`, async () => {
          stubFetch(buildResponse());

          assert.instanceOf(await send(), HologramRuntimeError);
          assert.deepStrictEqual(entries(), []);
        });
      }

      it("ends when the reply was made for another identity", async () => {
        stubFetch(
          replyWith({...withAction, identity: {identityTag: "2.tag-2"}}),
        );
        sinon.stub(console, "warn");

        await send();

        sinon.assert.notCalled(schedulePushedActionStub);
        assert.deepStrictEqual(entries(), []);
      });

      it("ends when the page reloads for another user", async () => {
        const reloadStub = sinon.stub(BrowserLocation, "reload");

        stubFetch(
          new Response("", {
            headers: {"hologram-user-changed": "true"},
            status: 403,
          }),
        );

        await send();

        sinon.assert.calledOnce(reloadStub);
        assert.deepStrictEqual(entries(), []);
      });

      it("goes on through a resend", async () => {
        sinon.stub(Sse, "reattach").callsFake(async () => {
          assert.deepStrictEqual(entries(), [{command: "my_command"}]);

          return true;
        });

        stubFetch(refusal(), replyWith());

        assert.isUndefined(await send());
        sinon.assert.calledTwice(fetchStub);
        assert.deepStrictEqual(entries(), []);
      });

      it("goes on after the request failed", async () => {
        sinon.stub(globalThis, "fetch").rejects(new TypeError("Failed"));

        assert.instanceOf(await send(), HologramRuntimeError);
        assertKeptAsFailed();
      });

      it("goes on after the resent request failed", async () => {
        sinon.stub(Sse, "reattach").resolves(true);

        fetchStub = sinon.stub(globalThis, "fetch");
        fetchStub.onFirstCall().resolves(refusal());
        fetchStub.onSecondCall().rejects(new TypeError("Failed"));

        assert.instanceOf(await send(), HologramRuntimeError);
        assertKeptAsFailed();
      });

      it("goes on after the tab failed to move onto the browser's session", async () => {
        sinon.stub(Sse, "reattach").rejects(new Error("not reattached"));
        stubFetch(refusal());

        assert.equal((await send()).message, "not reattached");
        assertKeptAsFailed();
      });

      for (const [description, buildResponseFields] of [
        ["a reply", () => ({})],
        [
          "an error status that carries a reply",
          () => ({
            headers: new Headers({"hologram-command-reply": "true"}),
            ok: false,
            status: 422,
          }),
        ],
        [
          "a reply that names one of the server's limits",
          () => ({
            headers: new Headers({"hologram-command-too-large": "true"}),
            ok: false,
            status: 413,
          }),
        ],
      ]) {
        it(`goes on after the body of ${description} was cut off`, async () => {
          const cutOff = async () => {
            throw new TypeError("network error");
          };

          stubFetch(
            replyWith(
              {},
              {...buildResponseFields(), json: cutOff, text: cutOff},
            ),
          );

          assert.instanceOf(await send(), HologramRuntimeError);
          assertKeptAsFailed();
        });
      }

      it("tells apart a command sent twice at once", async () => {
        const replies = [];

        sinon
          .stub(globalThis, "fetch")
          .callsFake(() => new Promise((resolve) => replies.push(resolve)));

        const first = Client.sendCommand(command);
        const second = Client.sendCommand(command);
        const [firstEntry] = entries();

        assert.equal(entries().length, 2);

        replies[1](replyWith());
        await second;

        assert.equal(entries().length, 1);
        assert.strictEqual(entries()[0], firstEntry);

        replies[0](replyWith());
        await first;

        assert.deepStrictEqual(entries(), []);
      });
    });

    it("dispatches each self-echoed action from the selfEchoes field", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo_a"),
                target: Type.bitstring("my_target"),
              }),
              Type.actionStruct({
                name: Type.atom("self_echo_b"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);
      await waitForEventLoop();

      sinon.assert.calledTwice(schedulePushedActionStub);

      sinon.assert.calledWith(
        schedulePushedActionStub,
        Type.actionStruct({name: Type.atom("self_echo_a"), target: target}),
        [],
      );

      sinon.assert.calledWith(
        schedulePushedActionStub,
        Type.actionStruct({name: Type.atom("self_echo_b"), target: target}),
        [],
      );
    });

    // A self echo is a broadcast the sender's own tab receives, and the server picked its targets
    // from the subscriptions the command was sent with. One of them can be a component of a page
    // the user has left since, which is skipped the way SSE skips a pushed action for a cid the
    // page does not hold, rather than raising for a target the page never had.
    it("skips a self echo whose target is not on the page", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo_a"),
                target: Type.bitstring("left_page_component"),
              }),
              Type.actionStruct({
                name: Type.atom("self_echo_b"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);
      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(
        schedulePushedActionStub,
        Type.actionStruct({name: Type.atom("self_echo_b"), target: target}),
        [],
      );
    });

    // The server picked the echoes' targets from the subscriptions the command was sent with. When
    // the reply names each echo's channel and the page the command was sent from has been left, an
    // echo goes only where the tab holds the receipt for its {channel, target}: the registry answers
    // for the page mounted since, which can hold the target cid without that subscription. While
    // the page is still the one mounted, the targets are its own subscriptions.
    describe("with selfEchoChannels", () => {
      const roomA = Type.atom("room_a");
      const roomB = Type.atom("room_b");

      const echo = (name, cid = "my_target") =>
        Type.actionStruct({
          name: Type.atom(name),
          target: Type.bitstring(cid),
        });

      const receipt = (channel, cid = "my_target") =>
        Type.tuple([channel, Type.bitstring(cid), Type.bitstring("token")]);

      const stubEchoReply = ({adds = Type.list(), channels, echoes}) => {
        fetchStub = sinon.stub(globalThis, "fetch").resolves({
          headers: new Headers(),
          ok: true,
          json: sinon.stub().resolves({
            action: serialized(Type.nil()),
            selfEchoChannels: serialized(Type.list(channels)),
            selfEchoes: serialized(Type.list(echoes)),
            status: 1,
            subReceiptAdds: serialized(adds),
            subReceiptDrops: serialized(Type.list()),
          }),
        });
      };

      it("schedules an echo whose {channel, target} the registry holds, once the page has been left", async () => {
        App.subscriptionReceiptRegistry.merge(
          Type.list([receipt(roomA)]),
          Type.list(),
        );

        stubEchoReply({channels: [roomA], echoes: [echo("self_echo")]});

        await Client.sendCommand(command, 2);
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          schedulePushedActionStub,
          echo("self_echo"),
          [],
        );
      });

      it("skips an echo whose {channel, target} the registry lacks, once the page has been left", async () => {
        App.subscriptionReceiptRegistry.merge(
          Type.list([receipt(roomB)]),
          Type.list(),
        );

        stubEchoReply({
          channels: [roomA, roomB],
          echoes: [echo("self_echo_a"), echo("self_echo_b")],
        });

        await Client.sendCommand(command, 2);
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          schedulePushedActionStub,
          echo("self_echo_b"),
          [],
        );
      });

      it("schedules an echo for a subscription the same reply adds", async () => {
        stubEchoReply({
          adds: Type.list([receipt(roomA)]),
          channels: [roomA],
          echoes: [echo("self_echo")],
        });

        await Client.sendCommand(command);
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          schedulePushedActionStub,
          echo("self_echo"),
          [],
        );
      });

      it("skips an echo whose target holds the receipt but is not on the page", async () => {
        App.subscriptionReceiptRegistry.merge(
          Type.list([receipt(roomA, "left_page_component")]),
          Type.list(),
        );

        stubEchoReply({
          channels: [roomA],
          echoes: [echo("self_echo", "left_page_component")],
        });

        await Client.sendCommand(command);
        await waitForEventLoop();

        sinon.assert.notCalled(schedulePushedActionStub);
      });

      it("skips an echo whose target is registered but holds no receipt, once the page has been left", async () => {
        stubEchoReply({channels: [roomA], echoes: [echo("self_echo")]});

        await Client.sendCommand(command, 2);
        await waitForEventLoop();

        sinon.assert.notCalled(schedulePushedActionStub);
      });

      // Another command on the page put the same subscription first, and its reply, with the
      // receipt, is still on its way.
      it("schedules an echo whose target holds no receipt while the page is still the one mounted", async () => {
        stubEchoReply({channels: [roomA], echoes: [echo("self_echo")]});

        await Client.sendCommand(command, 3);
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          schedulePushedActionStub,
          echo("self_echo"),
          [],
        );
      });
    });

    // A server of an earlier release sends no selfEchoChannels, and its echoes get the target
    // check alone.
    it("schedules an echo for a registered target with no receipt when the reply names no channels", async () => {
      fetchStub = sinon.stub(globalThis, "fetch").resolves({
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      await Client.sendCommand(command);
      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(
        schedulePushedActionStub,
        Type.actionStruct({name: Type.atom("self_echo"), target: target}),
        [],
      );
    });

    it("does not dispatch any self-echo when the selfEchoes field is an empty list", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);

      sinon.assert.notCalled(schedulePushedActionStub);
    });

    it("dispatches next_action before self-echoed actions", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(
            Type.actionStruct({name: Type.atom("next_action")}),
          ),
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);
      await waitForEventLoop();

      sinon.assert.calledTwice(schedulePushedActionStub);

      assert.deepStrictEqual(
        schedulePushedActionStub.firstCall.args[0],
        Type.actionStruct({name: Type.atom("next_action")}),
      );

      assert.deepStrictEqual(
        schedulePushedActionStub.secondCall.args[0],
        Type.actionStruct({name: Type.atom("self_echo"), target: target}),
      );
    });

    // The next action belongs to the page the command was sent from, which the caller names: the
    // displayed page for a command the user triggered, the parent action's page for one an action
    // put. A self echo is a broadcast, so it is passed on with no stamp and schedulePushed
    // stamps it with the page the registry answers for when it arrives, whichever page that is.
    it("stamps the next action with the epoch it is given, and leaves a self echo to be stamped on arrival", async () => {
      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(
            Type.actionStruct({name: Type.atom("next_action")}),
          ),
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command, 7);
      await waitForEventLoop();

      assertScheduled([], 7);
    });

    // The default's one job is to read the epoch before the request goes out. A navigation can
    // complete while the fetch is in flight, and a next action stamped on arrival would then pass
    // for the destination's and run there against a target that page never had. A self echo is the
    // other way round: the subscription it answers may have survived the navigation, so it is
    // passed on with no stamp, to be stamped on arrival and run on the destination if its target
    // is on that page.
    it("stamps the next action with the registry's epoch when the command is sent, and leaves a self echo to be stamped on arrival", async () => {
      let resolveFetch;

      const fetchPromise = new Promise((resolve) => {
        resolveFetch = resolve;
      });

      fetchStub = sinon.stub(globalThis, "fetch").returns(fetchPromise);

      const sendCommandPromise = Client.sendCommand(command);

      // A page transition completing mid-flight.
      PageEpochs.registryEpoch = 4;

      resolveFetch({
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(
            Type.actionStruct({name: Type.atom("next_action")}),
          ),
          selfEchoes: serialized(
            Type.list([
              Type.actionStruct({
                name: Type.atom("self_echo"),
                target: Type.bitstring("my_target"),
              }),
            ]),
          ),
          status: 1,
          subReceiptAdds: serialized(Type.list()),
          subReceiptDrops: serialized(Type.list()),
        }),
      });

      await sendCommandPromise;
      await waitForEventLoop();

      assertScheduled([], 3);
    });

    it("command fails due to network error", async () => {
      const networkError = new TypeError("Failed to fetch");

      fetchStub = sinon.stub(globalThis, "fetch").rejects(networkError);

      let errorThrown = false;

      try {
        await Client.sendCommand(command);
      } catch (error) {
        errorThrown = true;
        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(
          error.message,
          "command failed: TypeError: Failed to fetch",
        );
      }

      assert.isTrue(errorThrown, "Expected HologramRuntimeError to be thrown");

      sinon.assert.notCalled(schedulePushedActionStub);
    });

    it("merges adds and drops from the subReceiptAdds and subReceiptDrops fields into the registry", async () => {
      App.subscriptionReceiptRegistry.entries.clear();

      App.subscriptionReceiptRegistry.merge(
        Type.list([
          Type.tuple([
            Type.atom("room_a"),
            Type.bitstring("page"),
            Type.bitstring("token-a"),
          ]),
        ]),
        Type.list(),
      );

      const mockResponse = {
        headers: new Headers(),
        ok: true,
        json: sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(
            Type.list([
              Type.tuple([
                Type.atom("room_b"),
                Type.bitstring("page"),
                Type.bitstring("token-b"),
              ]),
            ]),
          ),
          subReceiptDrops: serialized(
            Type.list([
              Type.tuple([Type.atom("room_a"), Type.bitstring("page")]),
            ]),
          ),
        }),
      };

      fetchStub = sinon.stub(globalThis, "fetch").resolves(mockResponse);

      await Client.sendCommand(command);

      assert.isFalse(
        App.subscriptionReceiptRegistry.entries.has(
          encodedSubscriptionReceiptKey(Type.atom("room_a"), "page"),
        ),
      );

      const stored = App.subscriptionReceiptRegistry.entries.get(
        encodedSubscriptionReceiptKey(Type.atom("room_b"), "page"),
      );

      assert.equal(stored.data[2].text, "token-b");
    });

    describe("refused by middleware", () => {
      const receiptKey = encodedSubscriptionReceiptKey(
        Type.atom("room_a"),
        "page",
      );

      const refuseWith = (headers) => {
        const json = sinon.stub().resolves({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(
            Type.list([
              Type.tuple([
                Type.atom("room_a"),
                Type.bitstring("page"),
                Type.bitstring("token-a"),
              ]),
            ]),
          ),
          subReceiptDrops: serialized(Type.list()),
        });

        sinon.stub(globalThis, "fetch").resolves({
          headers: new Headers(headers),
          json,
          ok: false,
          status: 403,
        });

        return json;
      };

      const sendAndCatch = async () => {
        try {
          await Client.sendCommand(command);
        } catch (error) {
          return error;
        }

        return null;
      };

      it("merges the receipts of a body marked as a command's reply, then fails", async () => {
        refuseWith({"hologram-command-reply": "true"});

        const error = await sendAndCatch();

        const stored = App.subscriptionReceiptRegistry.entries.get(receiptKey);

        assert.equal(stored?.data[2].text, "token-a");

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 403");
      });

      it("delivers the self echoes of a body marked as a command's reply", async () => {
        const json = refuseWith({"hologram-command-reply": "true"});

        const echo = Type.actionStruct({
          name: Type.atom("self_echo"),
          target: target,
        });

        json.resolves({
          ...(await json()),
          selfEchoes: serialized(Type.list([echo])),
        });

        const error = await sendAndCatch();

        assert.deepStrictEqual(schedulePushedActionStub.args, [[echo, []]]);
        assert.equal(error?.message, "command failed: 403");
      });

      it("fails with the status when a body marked as a command's reply can't be read", async () => {
        const json = refuseWith({"hologram-command-reply": "true"});
        json.rejects(new SyntaxError("Unexpected end of JSON input"));

        const error = await sendAndCatch();

        sinon.assert.calledOnce(json);

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 403");
      });

      it("fails without reading a body that isn't marked", async () => {
        const json = refuseWith({});

        const error = await sendAndCatch();

        sinon.assert.notCalled(json);

        assert.instanceOf(error, HologramRuntimeError);
        assert.equal(error.message, "command failed: 403");
      });
    });

    describe("with a redirect", () => {
      const redirect = {
        pageModule: serialized(Type.alias("MyPage")),
        pageParams: serialized(Type.map()),
        to: "/my-page",
        type: "redirect",
      };

      const identity = {
        actorEntityId: "entity-2",
        actorKey: "u2",
        identityTag: "2.tag-2",
        userRow: {put_entity: {"MyApp.User": [{id: "entity-2"}]}},
      };

      const receipt = Type.tuple([
        Type.bitstring("ch1"),
        Type.bitstring("page"),
        Type.bitstring("receipt-1"),
      ]);

      const replyWith = (fields) => ({
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
        ok: true,
        json: async () => ({
          action: serialized(Type.nil()),
          selfEchoes: serialized(Type.list()),
          status: 1,
          subReceiptAdds: serialized(Type.list([receipt])),
          subReceiptDrops: serialized(Type.list()),
          ...fields,
        }),
      });

      let followingIdentity,
        followingRedirect,
        originalDataLayer,
        originalNavigationCount,
        warning;

      beforeEach(() => {
        originalDataLayer = Hologram.dataLayer;
        originalNavigationCount = Navigation.count;

        followingIdentity = sinon.spy();

        followingRedirect = sinon
          .stub(Navigation, "followCommandRedirect")
          .resolves();

        warning = sinon.stub(console, "warn");

        Hologram.dataLayer = {
          catchUpIdentity: () => null,
          commandIdentity: () => null,
          followReplyIdentity: followingIdentity,
        };

        Navigation.count = 7;
      });

      afterEach(() => {
        Hologram.dataLayer = originalDataLayer;
        Navigation.count = originalNavigationCount;
      });

      it("follows it with the epoch and the navigation count of when the command was sent", async () => {
        sinon.stub(globalThis, "fetch").callsFake(async () => {
          Navigation.count = 8;

          return replyWith({redirect});
        });

        await Client.sendCommand(command, 3);

        sinon.assert.calledOnceWithExactly(followingRedirect, redirect, 3, 7);
        sinon.assert.notCalled(warning);
      });

      it("keeps the navigation count of the first send for a command sent again", async () => {
        const refusal = {
          headers: new Headers({
            "hologram-csrf-token": "new-token",
            "hologram-identity-tag": "2.tag-2",
          }),
          ok: false,
          status: 403,
        };

        fetchStub = sinon.stub(globalThis, "fetch");

        fetchStub.onFirstCall().callsFake(async () => {
          Navigation.count = 8;

          return refusal;
        });

        fetchStub.onSecondCall().resolves(replyWith({redirect}));

        sinon.stub(Sse, "reattach").resolves(true);

        await Client.sendCommand(command, 3);

        sinon.assert.calledTwice(fetchStub);
        sinon.assert.calledOnceWithExactly(followingRedirect, redirect, 3, 7);
      });

      // The page it leads to is asked for with the receipts and as the user the reply brings.
      it("follows it after merging the receipts and following the identity", async () => {
        let receiptsSeen;

        followingRedirect.callsFake(async () => {
          receiptsSeen = App.subscriptionReceiptRegistry.entries.size;
        });

        sinon
          .stub(globalThis, "fetch")
          .resolves(replyWith({identity, redirect}));

        await Client.sendCommand(command);

        assert.equal(receiptsSeen, 1);
        sinon.assert.callOrder(followingIdentity, followingRedirect);
      });

      it("doesn't wait for the page it leads to", async () => {
        followingRedirect.returns(new Promise(() => {}));

        sinon.stub(globalThis, "fetch").resolves(replyWith({redirect}));

        await Client.sendCommand(command);

        sinon.assert.calledOnce(followingRedirect);
      });

      it("drops it and warns when the reply was made for another identity than the latest one", async () => {
        IdentityTracker.observe("3.tag-3");

        sinon.stub(Client, "settleIdentity").resolves();

        sinon
          .stub(globalThis, "fetch")
          .resolves(replyWith({identity, redirect}));

        await Client.sendCommand(command);

        sinon.assert.notCalled(followingRedirect);

        sinon.assert.calledOnceWithExactly(
          warning,
          "Hologram: dropped the actions of a command's reply that was made for another identity than the latest one:",
          ":my_command",
        );
      });

      describe("without a data layer", () => {
        beforeEach(() => {
          Hologram.dataLayer = null;

          sinon.stub(Client, "settleIdentity").resolves();
        });

        it("drops it and warns when the reply is older than the latest identity", async () => {
          IdentityTracker.observe("3.tag-3");

          sinon.stub(globalThis, "fetch").resolves(replyWith({redirect}));

          await Client.sendCommand(command);

          sinon.assert.notCalled(followingRedirect);
          sinon.assert.calledOnce(warning);
        });

        it("drops it and warns when the identity changes while the body is on its way", async () => {
          const reply = replyWith({redirect});

          sinon.stub(globalThis, "fetch").resolves({
            ...reply,
            json: async () => {
              IdentityTracker.observe("3.tag-3");

              return reply.json();
            },
          });

          await Client.sendCommand(command);

          sinon.assert.notCalled(followingRedirect);
          sinon.assert.calledOnce(warning);
        });

        it("follows it when the reply is the one that moves the identity", async () => {
          IdentityTracker.observe("1.tag-1");

          sinon.stub(globalThis, "fetch").resolves(replyWith({redirect}));

          await Client.sendCommand(command);

          sinon.assert.calledOnce(followingRedirect);
          sinon.assert.notCalled(warning);
        });

        it("follows it when the reply was made for a cleared session", async () => {
          IdentityTracker.observe("3.tag-3");

          sinon.stub(globalThis, "fetch").resolves({
            ...replyWith({redirect}),
            headers: new Headers({"hologram-identity-tag": "none.tag-0"}),
          });

          await Client.sendCommand(command);

          sinon.assert.calledOnce(followingRedirect);
          sinon.assert.notCalled(warning);
        });
      });

      it("follows nothing when the reply carries none", async () => {
        sinon.stub(globalThis, "fetch").resolves(replyWith({}));

        await Client.sendCommand(command);

        sinon.assert.notCalled(followingRedirect);
      });
    });

    describe("the receipts of a reply whose page has been left", () => {
      const keptReceipt = Type.tuple([
        Type.atom("room_a"),
        Type.bitstring("layout"),
        Type.bitstring("token-a"),
      ]);

      beforeEach(() => {
        App.subscriptionReceiptRegistry.merge(
          Type.list([keptReceipt]),
          Type.list(),
        );

        fetchStub = sinon.stub(globalThis, "fetch").resolves({
          headers: new Headers(),
          ok: true,
          json: sinon.stub().resolves({
            action: serialized(Type.nil()),
            selfEchoes: serialized(Type.list()),
            status: 1,
            subReceiptAdds: serialized(
              Type.list([
                Type.tuple([
                  Type.atom("room_b"),
                  Type.bitstring("layout"),
                  Type.bitstring("token-b"),
                ]),
              ]),
            ),
            subReceiptDrops: serialized(
              Type.list([
                Type.tuple([Type.atom("room_a"), Type.bitstring("layout")]),
              ]),
            ),
          }),
        });
      });

      it("are left out of the registry, which answers for the page mounted since", async () => {
        await Client.sendCommand(command, 2);

        assert.deepStrictEqual(
          Array.from(App.subscriptionReceiptRegistry.entries.values()),
          [keptReceipt],
        );
      });

      it("are merged while the page is still the one mounted", async () => {
        await Client.sendCommand(command, 3);

        assert.deepStrictEqual(
          Array.from(App.subscriptionReceiptRegistry.entries.keys()),
          [encodedSubscriptionReceiptKey(Type.atom("room_b"), "layout")],
        );
      });

      // A page fetched in advance, mounted later, would present the token the command revoked.
      it("leave out of the claim of a page on its way the receipt they drop, while the page is still the one mounted", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Client.sendCommand(command, 3);

          assert.equal(claim.size, 0);
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      // The server kept the binding, which the page on its way may hold.
      it("leave in the claim of a page on its way the receipt they drop when the server refused the drops", async () => {
        fetchStub.restore();

        fetchStub = sinon.stub(globalThis, "fetch").resolves({
          headers: new Headers(),
          ok: true,
          json: sinon.stub().resolves({
            action: serialized(Type.nil()),
            selfEchoes: serialized(Type.list()),
            status: 1,
            subReceiptAdds: serialized(Type.list()),
            subReceiptDrops: serialized(
              Type.list([
                Type.tuple([Type.atom("room_a"), Type.bitstring("layout")]),
              ]),
            ),
            subReceiptDropsRefused: true,
          }),
        });

        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Client.sendCommand(command, 3);

          assert.deepStrictEqual(Array.from(claim.values()), [keptReceipt]);
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      it("leave the claim of a page on its way alone once the page has been left", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Client.sendCommand(command, 2);

          assert.deepStrictEqual(Array.from(claim.values()), [keptReceipt]);
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });
    });
  });

  describe("whenConnected()", () => {
    it("passes the timeout to the connection and answers its result", async () => {
      const stub = sinon.stub(Connection, "whenConnected").resolves(true);

      try {
        assert.isTrue(await Client.whenConnected(123));
        sinon.assert.calledOnceWithExactly(stub, 123);
      } finally {
        stub.restore();
      }
    });
  });
});
