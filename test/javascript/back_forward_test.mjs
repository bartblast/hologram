"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  errorsRaisedLater,
  installOpfs,
  ownUrl,
  registerWebApis,
  sinon,
  snapshotKeyOf,
  waitForEventLoop,
} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import AwaitedReplies from "../../assets/js/awaited_replies.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import BootData from "../../assets/js/boot_data.mjs";
import BootState from "../../assets/js/boot_state.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import ElementRefRegistry from "../../assets/js/element_ref_registry.mjs";
import EtsStorage from "../../assets/js/ets_storage.mjs";
import EventListenerRegistry from "../../assets/js/event_listener_registry.mjs";
import EventListeners from "../../assets/js/event_listeners.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageCodeRetry from "../../assets/js/page_code_retry.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageSnapshots from "../../assets/js/page_snapshots.mjs";
import PageTransition from "../../assets/js/page_transition.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Sse from "../../assets/js/sse.mjs";
import Type from "../../assets/js/type.mjs";
import Vdom from "../../assets/js/vdom.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("BackForward", () => {
  // The page a test starts with stands under the address bar's URL. The runtime sets the failure
  // handler when the document starts, which runs once per file.
  beforeEach(() => {
    BackForward.isPageAtLocation = true;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = true;
    BackForward.pageUrl = ownUrl();

    ScriptRegistry.failureHandler = (digest, path, isFetchFailure) =>
      PageCode.handleScriptFailure(digest, path, isFetchFailure);
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    BackForward.isPageAtLocation = false;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = false;
    BackForward.pageUrl = null;
    BackForward.restoreEpoch = null;
    PageMount.hasFailed = false;

    PageCodeRetry.reset();
    ScriptRegistry.failureHandler = null;
    ScriptRegistry.paths.clear();
  });

  // A boot data field holds a term the way the server sends it: serialized, and already parsed
  // along with the rest of the block.
  const serialized = (term) => JSON.parse(Serializer.serialize(term, "server"));

  const serializedPage = (module, params) => ({
    pageModule: serialized(module),
    pageParams: serialized(params),
  });

  const documentFieldNames = [
    "assetManifest",
    "chunksDigest",
    "csrfToken",
    "identityTag",
    "initialChunkDigests",
    "initialPageDigest",
    "instanceId",
    "instanceToken",
  ];

  const removeBlock = () =>
    document
      .querySelectorAll("#hologram-boot-data")
      .forEach((block) => block.remove());

  // Makes the document one the server answered with the given page.
  const loadDocument = (pageFields) => {
    removeBlock();

    const block = document.createElement("script");
    block.type = "application/json";
    block.id = "hologram-boot-data";
    block.textContent = JSON.stringify({pageDigest: "page-1", ...pageFields});
    document.body.appendChild(block);

    BootData.read();
  };

  // Both ways a snapshot is restored: into the document on screen, on a popstate, and into a
  // document the browser loaded for Back or Forward. They check it the same way, and differ in what
  // they do without it.
  describe("check of a snapshot", () => {
    const pageModule = Type.atom("Elixir.MyApp.CheckedPage");

    let consoleErrorStub,
      fetchPageDigestStub,
      fetchPageStub,
      mountWhenReadyStub,
      originalFields,
      originalHistoryId,
      originalState,
      originalUrl,
      registryEpoch,
      reloadStub,
      restorePageStateStub;

    let historyIdCount = 0;

    const announce = (...digests) => {
      globalThis.Hologram.pendingScripts = digests.map((digest) => ({
        define: () => null,
        digest: digest,
      }));

      ScriptRegistry.defineLoaded({});
    };

    const chunkScripts = () =>
      Array.from(
        document.head.querySelectorAll(
          'script[src="/hologram/chunk-CHECKED-CHUNK.js"]',
        ),
      );

    const pageBundleScripts = () =>
      Array.from(document.head.querySelectorAll('script[src*="CheckedPage"]'));

    // Taken by another document, for the identity and with the code the tests start with.
    const snapshot = (fields = {}) => ({
      awaitedReplies: [],
      awaitingActions: [],
      chunkDigests: ["CHECKED-CHUNK"],
      chunksDigest: "CHUNKS1",
      componentRegistryEntries: Type.map(),
      dataModelBundleDigest: "MODEL1",
      identityPeriod: "period-of-another-document",
      identityTag: "1.tag-1",
      instanceId: "restored-instance",
      instanceToken: "restored-instance-token",
      pageDigest: "page-1",
      pageModule: pageModule,
      pageParams: Type.map(),
      requestedPage: null,
      runtimeDigest: "RUNTIME1",
      scrollPosition: [0, 0],
      subscriptionReceipts: [],
      url: ownUrl(),
      ...fields,
    });

    // Filed under a history id of its own each time, since the handler keeps what it reads.
    const goBackTo = (pageSnapshot) => {
      const historyId = `history-checked-${++historyIdCount}`;

      sessionStorage.setItem(
        snapshotKeyOf(historyId),
        Serializer.serialize(pageSnapshot, "client"),
      );

      return BackForward.handlePopstateEvent({state: historyId});
    };

    const assertEntryPageAskedFor = () => {
      sinon.assert.notCalled(reloadStub);
      sinon.assert.calledOnce(fetchPageStub);

      assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
    };

    const assertEntryReloaded = () => {
      sinon.assert.notCalled(fetchPageStub);
      sinon.assert.calledOnce(reloadStub);
    };

    // The document mounts what the server rendered it with.
    const assertDocumentLeftAsItIs = () => {
      sinon.assert.notCalled(fetchPageStub);
      sinon.assert.notCalled(reloadStub);
      assert.strictEqual(PageEpochs.registryEpoch, registryEpoch);
    };

    // The identity changes back too: the page can hold what the one in between put in it.
    const changeIdentity = () => {
      IdentityTracker.observe("2.tag-2");
      IdentityTracker.observe("1.tag-1");
    };

    const changeUrl = () =>
      history.replaceState(history.state, "", "?filter=checked");

    const paths = [
      {
        assertAddressRefused: assertEntryReloaded,
        assertBundleFailed: assertEntryReloaded,
        assertRefused: assertEntryPageAskedFor,
        name: "on Back or Forward in a document",
        restore: goBackTo,
      },
      {
        assertAddressRefused: assertDocumentLeftAsItIs,
        assertBundleFailed: assertDocumentLeftAsItIs,
        assertRefused: assertDocumentLeftAsItIs,
        name: "in a document loaded by Back or Forward",
        restore: (pageSnapshot) =>
          BackForward.restoreStartSnapshot(pageSnapshot),
      },
    ];

    beforeEach(() => {
      originalFields = Object.fromEntries(
        documentFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      originalHistoryId = BackForward.historyId;
      originalState = history.state;
      originalUrl = window.location.href;
      registryEpoch = PageEpochs.registryEpoch;

      IdentityTracker.init("1.tag-1");
      BootState.state = "rendered";
      PageRender.virtualDocument = {sel: "html", data: {}, children: []};

      loadDocument({
        ...serializedPage(pageModule, Type.map()),
        assetManifest: {
          "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
          "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
        },
        chunksDigest: "CHUNKS1",
      });

      consoleErrorStub = sinon.stub(console, "error");
      fetchPageStub = sinon.stub(Client, "fetchPage");
      mountWhenReadyStub = sinon.stub(PageMount, "mountWhenReady");
      reloadStub = sinon.stub(BrowserLocation, "reload");
      restorePageStateStub = sinon.stub(PageMount, "restorePageState");

      fetchPageDigestStub = sinon
        .stub(Client, "fetchPageDigest")
        .callsFake((_pageModule, onSuccess) => {
          onSuccess("page-1");

          return Promise.resolve("page-1");
        });
    });

    afterEach(() => {
      fetchPageDigestStub.restore();
      restorePageStateStub.restore();
      reloadStub.restore();
      mountWhenReadyStub.restore();
      fetchPageStub.restore();
      consoleErrorStub.restore();

      document.head
        .querySelectorAll("script[src^='/hologram/']")
        .forEach((script) => script.remove());

      ScriptRegistry.statuses.clear();
      MountGate.require([]);
      MountGate.cancel();
      LiveReload.pageBundleDigests.delete(pageModule.value);
      LiveReload.requestedPageDigests.delete(pageModule.value);

      sessionStorage.clear();
      history.replaceState(originalState, "", originalUrl);
      clearIdentityTracker();

      // With no block left, a read holds no boot data, so none leaks into a later test.
      removeBlock();
      BootData.read();

      for (const name of documentFieldNames) {
        globalThis.Hologram[name] = originalFields[name];
      }

      BackForward.historyId = originalHistoryId;
      globalThis.Hologram.config.liveReload = false;
      BootState.state = "pending";
      PageEpochs.deadEpochs.clear();
      PageEpochs.domEpoch = 0;
      PageTransition.loadingPageModule = null;
      PageEpochs.registryEpoch = 0;
      PageRender.virtualDocument = null;
    });

    for (const {
      assertAddressRefused,
      assertBundleFailed,
      assertRefused,
      name,
      restore,
    } of paths) {
      describe(name, () => {
        it("restores a snapshot that nothing refuses", async () => {
          const restoring = restore(snapshot());
          await waitForEventLoop();

          announce("CHECKED-CHUNK");
          await waitForEventLoop();

          // The page's own bundle is still loading.
          sinon.assert.notCalled(restorePageStateStub);

          announce("page-1");
          await restoring;
          await waitForEventLoop();

          sinon.assert.calledOnce(restorePageStateStub);
          sinon.assert.notCalled(fetchPageStub);
          sinon.assert.notCalled(reloadStub);
        });

        for (const [difference, fields] of [
          ["identity", {identityTag: "2.tag-2"}],
          ["page bundle", {pageDigest: "page-0"}],
          ["runtime", {runtimeDigest: "RUNTIME0"}],
          ["data model", {dataModelBundleDigest: "MODEL0"}],
          ["chunks digest", {chunksDigest: "CHUNKS0"}],
        ]) {
          it(`passes over a snapshot taken with another ${difference}, and asks for none of its chunks`, async () => {
            await restore(snapshot(fields));
            await waitForEventLoop();

            sinon.assert.notCalled(restorePageStateStub);
            assert.deepStrictEqual(chunkScripts(), []);
            assertRefused();
          });
        }

        it("passes over a snapshot of a page left during an asynchronous action, and asks for none of its chunks", async () => {
          await restore(
            snapshot({awaitingActions: [{actorKeyChanges: 0, target: "page"}]}),
          );

          await waitForEventLoop();

          sinon.assert.notCalled(restorePageStateStub);
          assert.deepStrictEqual(chunkScripts(), []);
          assertRefused();
        });

        for (const [state, entry] of [
          ["before a command's reply", {command: "my_command"}],
          [
            "as a command's request failed",
            {command: "my_command", failedAt: 1},
          ],
        ]) {
          it(`passes over a snapshot of a page left ${state}, and asks for none of its chunks`, async () => {
            await restore(snapshot({awaitedReplies: [entry]}));
            await waitForEventLoop();

            sinon.assert.notCalled(restorePageStateStub);
            assert.deepStrictEqual(chunkScripts(), []);
            assertRefused();
          });
        }

        it("restores a snapshot taken before snapshots saved the awaited replies", async () => {
          const oldSnapshot = snapshot();
          delete oldSnapshot.awaitedReplies;

          const restoring = restore(oldSnapshot);
          await waitForEventLoop();

          announce("CHECKED-CHUNK", "page-1");
          await restoring;
          await waitForEventLoop();

          sinon.assert.calledOnce(restorePageStateStub);
          sinon.assert.notCalled(fetchPageStub);
          sinon.assert.notCalled(reloadStub);
        });

        for (const [changed, change, assertGivenWay] of [
          ["identity", changeIdentity, assertRefused],
          ["URL", changeUrl, assertAddressRefused],
          [
            "identity and the URL",
            () => {
              changeIdentity();
              changeUrl();
            },
            assertAddressRefused,
          ],
        ]) {
          for (const [waitedFor, loadedBefore, loadedAfter] of [
            ["its chunks load", [], ["CHECKED-CHUNK", "page-1"]],
            [
              "the page's bundle loads after its chunks",
              ["CHECKED-CHUNK"],
              ["page-1"],
            ],
          ]) {
            it(`passes over a snapshot when the ${changed} changes while ${waitedFor}`, async () => {
              const restoring = restore(snapshot());
              await waitForEventLoop();

              assert.strictEqual(chunkScripts().length, 1);

              announce(...loadedBefore);
              await waitForEventLoop();

              change();
              announce(...loadedAfter);
              await restoring;
              await waitForEventLoop();

              sinon.assert.notCalled(restorePageStateStub);
              sinon.assert.notCalled(mountWhenReadyStub);
              assertGivenWay();
            });
          }
        }

        it("restores nothing when the page's bundle fails after the chunks are in", async () => {
          const restoring = restore(snapshot());
          await waitForEventLoop();

          announce("CHECKED-CHUNK");
          await waitForEventLoop();

          errorsRaisedLater(() => ScriptRegistry.markFailed("page-1"));
          await restoring;
          await waitForEventLoop();

          sinon.assert.notCalled(restorePageStateStub);
          sinon.assert.notCalled(mountWhenReadyStub);
          assertBundleFailed();
        });
      });
    }

    // Only there is the server asked which bundle serves the page, and the URL asked about before
    // the chunks are in.
    describe("before the chunks are asked for, on Back or Forward in a document", () => {
      for (const [changed, change, assertGivenWay] of [
        ["identity", changeIdentity, assertEntryPageAskedFor],
        ["URL", changeUrl, assertEntryReloaded],
      ]) {
        it(`asks for neither the page's bundle nor the chunks when the ${changed} changes while the server names the bundle`, async () => {
          fetchPageDigestStub.callsFake((_pageModule, onSuccess) => {
            change();
            onSuccess("page-1");

            return Promise.resolve("page-1");
          });

          await goBackTo(snapshot());
          await waitForEventLoop();

          sinon.assert.calledOnce(fetchPageDigestStub);
          sinon.assert.notCalled(restorePageStateStub);
          assert.deepStrictEqual(chunkScripts(), []);
          assert.deepStrictEqual(pageBundleScripts(), []);
          assert.isNull(LiveReload.heldPageDigest(pageModule));
          assertGivenWay();
        });

        // Where live reload runs, the server is asked about the page before anything else is.
        for (const [answer, respond] of [
          ["answers", () => Promise.resolve("page-1")],
          ["gives no answer", () => Promise.reject(new Error("Timeout"))],
        ]) {
          it(`asks for neither the page's bundle nor the chunks when the ${changed} changes before the server ${answer} where live reload runs`, async () => {
            globalThis.Hologram.config.liveReload = true;

            fetchPageDigestStub.callsFake(() => {
              change();

              return respond();
            });

            await goBackTo(snapshot());
            await waitForEventLoop();

            sinon.assert.calledOnce(fetchPageDigestStub);
            sinon.assert.notCalled(restorePageStateStub);
            assert.deepStrictEqual(chunkScripts(), []);
            assert.deepStrictEqual(pageBundleScripts(), []);
            assertGivenWay();
          });
        }
      }

      // A Link to the page was clicked before the Back or Forward, and its mount was still waiting.
      it("asks for no chunks when the page mounts under another bundle before the server gives no answer where live reload runs", async () => {
        globalThis.Hologram.config.liveReload = true;

        const isRegisteredStub = sinon
          .stub(PageCode, "isPageModuleRegistered")
          .returns(false);

        fetchPageDigestStub.callsFake(() => {
          isRegisteredStub.returns(true);
          LiveReload.recordPageBundle(pageModule, "page-2");

          return Promise.reject(new Error("Timeout"));
        });

        try {
          // Not awaited, as it waits for the chunks when the check lets the snapshot through.
          goBackTo(snapshot());
          await waitForEventLoop();
        } finally {
          isRegisteredStub.restore();
        }

        sinon.assert.calledOnce(fetchPageDigestStub);
        sinon.assert.notCalled(restorePageStateStub);
        assert.deepStrictEqual(chunkScripts(), []);
        assertEntryPageAskedFor();
      });

      it("asks for no chunks when the URL changes while the snapshot is read", async () => {
        const restoring = goBackTo(snapshot());

        changeUrl();
        await restoring;
        await waitForEventLoop();

        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.notCalled(restorePageStateStub);
        assert.deepStrictEqual(chunkScripts(), []);
        assertEntryReloaded();
      });

      // It belongs to a navigation the Back or Forward took over from, and the entry is loaded
      // afresh only once what the person wrote is saved.
      it("lets go of a mount still waiting when the URL changes while the snapshot is read", async () => {
        const restoring = goBackTo(snapshot());

        MountGate.require(["LEFT-PAGE"]);
        MountGate.mountWhenReady(() => null);

        changeUrl();
        await restoring;

        assert.isNull(MountGate.pendingMount);
        assert.strictEqual(MountGate.requiredDigests.size, 0);
      });
    });

    for (const [changed, change, assertGivenWay] of [
      ["identity", changeIdentity, assertEntryPageAskedFor],
      ["URL", changeUrl, assertEntryReloaded],
    ]) {
      // The snapshot gives way once, and the bundle that fails afterwards changes nothing.
      it(`passes over a snapshot before the page's bundle fails when the ${changed} changes while its chunks load, on Back or Forward in a document`, async () => {
        await goBackTo(snapshot());
        await waitForEventLoop();

        change();
        announce("CHECKED-CHUNK");
        await waitForEventLoop();

        assertGivenWay();

        errorsRaisedLater(() => ScriptRegistry.markFailed("page-1"));
        await waitForEventLoop();

        sinon.assert.notCalled(restorePageStateStub);
        assertGivenWay();
      });
    }

    it("tells the fetch of the entry's page when a later navigation takes over", async () => {
      changeIdentity();
      await goBackTo(snapshot());
      await waitForEventLoop();

      const [, , {isTakenOver}] = fetchPageStub.firstCall.args;
      assert.isFalse(isTakenOver());

      Navigation.begin();
      assert.isTrue(isTakenOver());
    });

    // The page being left runs no actions any more, so it can't stay on screen.
    describe("when the page's bundle fails after the chunks are in, on Back or Forward in a document", () => {
      // Up to the wait for the page's bundle.
      const goBackToBundleWait = async () => {
        await goBackTo(snapshot());
        await waitForEventLoop();

        announce("CHECKED-CHUNK");
        await waitForEventLoop();
      };

      const failBundle = () =>
        errorsRaisedLater(() => pageBundleScripts()[0].onerror());

      it("reloads the entry for the next document to restore the snapshot", async () => {
        // The browser is on the entry by the time its popstate comes.
        history.replaceState("history-bundle-failed", "");

        await goBackToBundleWait();

        const epoch = PageEpochs.registryEpoch;

        assert.isFalse(PageEpochs.deadEpochs.has(epoch));

        const errors = failBundle();
        await waitForEventLoop();

        assert.strictEqual(errors.length, 1);
        assert.isTrue(PageEpochs.deadEpochs.has(epoch));
        sinon.assert.notCalled(restorePageStateStub);
        assertEntryReloaded();
        assert.isTrue(BackForward.wasReloadedForHistoryEntry());

        // The left page is still on screen, so the bundle isn't fetched again in place.
        assert.equal(PageCodeRetry.entries.size, 0);
      });

      it("reloads nothing when a later navigation began before", async () => {
        await goBackToBundleWait();

        Navigation.begin();
        failBundle();
        await waitForEventLoop();

        sinon.assert.notCalled(restorePageStateStub);
        sinon.assert.notCalled(reloadStub);
      });

      // The visitor is leaving the document, which a reload would cancel.
      it("reloads the entry only once the wait is over when beforeunload just fired", async () => {
        await goBackToBundleWait();

        const clock = sinon.useFakeTimers({
          toFake: ["performance", "setTimeout"],
        });

        try {
          AwaitedReplies.noteBeforeunload();
          clock.tick(10);

          failBundle();

          await clock.tickAsync(4_999);
          sinon.assert.notCalled(reloadStub);

          await clock.tickAsync(1);
          assertEntryReloaded();
        } finally {
          clock.restore();
        }
      });
    });
  });

  describe("findDocumentSnapshot()", () => {
    const address = "/page-1?tab=1";
    const pageSnapshot = {url: address};

    let getStub, historyId, isBackForwardLoadStub, wasReloadedStub;

    beforeEach(() => {
      historyId = BackForward.historyId;
      BackForward.historyId = "history-1";

      getStub = sinon.stub(PageSnapshots, "get").resolves(null);
      getStub.withArgs("history-1", address).resolves(pageSnapshot);

      isBackForwardLoadStub = sinon
        .stub(BackForward, "isBackForwardLoad")
        .returns(false);

      wasReloadedStub = sinon
        .stub(BackForward, "wasReloadedForHistoryEntry")
        .returns(false);
    });

    afterEach(() => {
      wasReloadedStub.restore();
      isBackForwardLoadStub.restore();
      getStub.restore();
      BackForward.historyId = historyId;
    });

    it("finds the snapshot saved under the address of the entry a Back or Forward loaded the document for", async () => {
      isBackForwardLoadStub.returns(true);

      assert.strictEqual(
        await BackForward.findDocumentSnapshot({address}),
        pageSnapshot,
      );
    });

    it("finds the snapshot when the document before reloaded for a Back or Forward", async () => {
      wasReloadedStub.returns(true);

      assert.strictEqual(
        await BackForward.findDocumentSnapshot({address}),
        pageSnapshot,
      );
    });

    // A reload, or a link to the URL the tab already shows, which keeps the entry and its state.
    it("finds nothing when the document was not loaded by Back or Forward", async () => {
      assert.isNull(await BackForward.findDocumentSnapshot({address}));
    });

    it("finds nothing when no snapshot is saved under the address", async () => {
      isBackForwardLoadStub.returns(true);

      assert.isNull(
        await BackForward.findDocumentSnapshot({address: "/page-1?tab=2"}),
      );
    });

    it("finds nothing when the id of the document's entry isn't known", async () => {
      isBackForwardLoadStub.returns(true);
      BackForward.historyId = null;

      assert.isNull(await BackForward.findDocumentSnapshot({address}));
      sinon.assert.notCalled(getStub);
    });
  });

  describe("handlePopstateEvent()", () => {
    // A snapshot is restored only for the identity it was taken for, so the tests that restore one
    // seed it with the current period. The page has had its first render, unless a test says
    // otherwise: a popstate before it waits for it.
    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      BootState.state = "rendered";
      PageRender.virtualDocument = {sel: "html", data: {}, children: []};
    });

    afterEach(() => {
      clearIdentityTracker();
      BootState.state = "pending";
      BootState.waiters = [];
      PageUser.identityPeriod = null;
      PageRender.virtualDocument = null;
    });

    describe("the binding of the left page's subscriptions", () => {
      let abortStub, registryEpochAtAbort, reloadStub;

      beforeEach(() => {
        registryEpochAtAbort = null;

        abortStub = sinon
          .stub(Client, "abortBinding")
          .callsFake(() => (registryEpochAtAbort = PageEpochs.registryEpoch));

        reloadStub = sinon.stub(BrowserLocation, "reload");
      });

      afterEach(() => {
        reloadStub.restore();
        abortStub.restore();
        sessionStorage.clear();
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      it("is called off once the page is left", async () => {
        await BackForward.handlePopstateEvent({state: "history-binding-1"});

        sinon.assert.calledOnce(abortStub);
        assert.equal(registryEpochAtAbort, 1);
      });

      it("goes on when a navigation takes over before the page is left", async () => {
        const restoring = BackForward.handlePopstateEvent({
          state: "history-binding-2",
        });

        Navigation.count += 1;
        await restoring;

        sinon.assert.notCalled(abortStub);
      });
    });

    // A click on a Link, say, while the snapshot is read. What the visitor did last is that.
    it("leaves the entry to a navigation that started while the snapshot was read", async () => {
      const originalConfig = globalThis.Hologram.config;
      globalThis.Hologram.config = {...originalConfig, liveReload: true};

      sessionStorage.setItem(
        snapshotKeyOf("history-overtaken"),
        Serializer.serialize(
          {
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: "overtaken-instance",
            instanceToken: "overtaken-instance-token",
            pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
            pageParams: Type.map(),
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
            url: ownUrl(),
          },
          "client",
        ),
      );

      let answer;

      const fetchStub = sinon
        .stub(Client, "fetchPageDigest")
        .returns(new Promise((resolve) => (answer = resolve)));

      const fetchPageStub = sinon
        .stub(Client, "fetchPage")
        .rejects(new Error("not to be fetched"));

      const historyId = BackForward.historyId;
      const registryEpoch = PageEpochs.registryEpoch;

      try {
        const restoring = BackForward.handlePopstateEvent({
          state: "history-overtaken",
        });

        await waitForEventLoop();

        sinon.assert.calledOnce(fetchStub);

        Navigation.count += 1;

        answer("overtaken-digest");
        await restoring;

        sinon.assert.notCalled(fetchPageStub);
        assert.equal(BackForward.historyId, historyId);
        assert.equal(PageEpochs.registryEpoch, registryEpoch);
      } finally {
        fetchPageStub.restore();
        fetchStub.restore();
        sessionStorage.clear();
        globalThis.Hologram.config = originalConfig;
      }
    });

    // The entry's page would run the same code the server can no longer serve.
    describe("in a tab the server stopped serving", () => {
      let record, reloadStub;

      beforeEach(() => {
        reloadStub = sinon.stub(BrowserLocation, "reload");

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => true,
        };
      });

      // A popstate that read a snapshot advanced the registry's epoch, which leaves a navigation
      // under way until a mount closes it - and these tests never mount.
      afterEach(() => {
        reloadStub.restore();
        Hologram.dataLayer = null;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      it("loads the entry afresh once what the person wrote is saved", async () => {
        const restoring = BackForward.handlePopstateEvent({
          state: "history-stopped-1",
        });

        await waitForEventLoop();

        sinon.assert.notCalled(reloadStub);

        record();
        await restoring;

        sinon.assert.calledOnce(reloadStub);
      });

      it("gives up the mount that waits for the page being left before the save is waited for", async () => {
        const mount = sinon.stub();

        ScriptRegistry.statuses.set("stopped-left-page", "requested");
        MountGate.require(["stopped-left-page"]);
        MountGate.mountWhenReady(mount);

        try {
          const restoring = BackForward.handlePopstateEvent({
            state: "history-stopped-3",
          });

          await waitForEventLoop();

          sinon.assert.notCalled(reloadStub);
          assert.isFalse(MountGate.requires("stopped-left-page"));

          ScriptRegistry.statuses.set("stopped-left-page", "loaded");
          MountGate.settle();

          sinon.assert.notCalled(mount);

          record();
          await restoring;

          sinon.assert.calledOnce(reloadStub);
        } finally {
          MountGate.cancel();
          MountGate.require([]);
          ScriptRegistry.statuses.delete("stopped-left-page");
        }
      });

      it("leaves the entry to a navigation that took over while saving", async () => {
        const restoring = BackForward.handlePopstateEvent({
          state: "history-stopped-2",
        });

        await waitForEventLoop();

        Navigation.count += 1;

        record();
        await restoring;

        sinon.assert.notCalled(reloadStub);
      });

      // The stop can arrive while the snapshot is read.
      it("loads the entry afresh when the stop arrives while the snapshot is read", async () => {
        const saving = sinon.stub().resolves(null);
        const stopped = sinon.stub();

        stopped.onFirstCall().returns(false);
        stopped.returns(true);

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: saving,
          stopped,
        };

        await BackForward.handlePopstateEvent({state: "history-stopped-4"});

        sinon.assert.calledOnce(saving);
        sinon.assert.calledOnce(reloadStub);
      });

      // Or while the page's bundle is asked for, before the snapshot is restored.
      it("loads the entry afresh when the stop arrives before the snapshot is restored", async () => {
        const saving = sinon.stub().resolves(null);
        const stopped = sinon.stub().returns(false);

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: saving,
          stopped,
        };

        sessionStorage.setItem(
          snapshotKeyOf("history-stopped-5"),
          Serializer.serialize(
            {
              componentRegistryEntries: Type.map(),
              identityPeriod: IdentityTracker.period,
              instanceId: "popstate-instance",
              instanceToken: "popstate-instance-token",
              pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
              pageParams: Type.map(),
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url: ownUrl(),
            },
            "client",
          ),
        );

        const fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            stopped.returns(true);

            return onSuccess("stopped-5-digest");
          });

        const historyId = BackForward.historyId;

        try {
          await BackForward.handlePopstateEvent({state: "history-stopped-5"});
        } finally {
          fetchStub.restore();
          sessionStorage.clear();

          document.head
            .querySelectorAll("script[src^='/hologram/']")
            .forEach((script) => script.remove());

          ScriptRegistry.statuses.clear();
          MountGate.require([]);
          MountGate.cancel();
        }

        sinon.assert.calledOnce(saving);
        sinon.assert.calledOnce(reloadStub);
        assert.equal(BackForward.historyId, historyId);
      });

      // The browser scrolls to a #fragment of the page on screen, which is not leaving it.
      it("leaves a jump to a fragment of the page on screen alone", async () => {
        BackForward.historyId = "history-stopped-3";

        try {
          await BackForward.handlePopstateEvent({state: "history-stopped-3"});
        } finally {
          BackForward.historyId = null;
        }

        sinon.assert.notCalled(reloadStub);
      });
    });

    // The history's side of the navigation boundary. The handler needs a page to restore, and
    // the only way in from outside is the storage it reads: a snapshot is seeded in session
    // storage, which the handler reads before OPFS, under the key it derives from the history id.
    it("detaches the listeners of the page being left", async () => {
      const handler = sinon.spy();
      const instanceId = App.instanceId;
      const instanceToken = App.instanceToken;

      const pageSnapshot = {
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "popstate-instance",
        instanceToken: "popstate-instance-token",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-1"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");

      try {
        EventListenerRegistry.reconcile([
          {
            target: window,
            ...EventListeners.domEvent(window, "keydown"),
            handler,
          },
        ]);

        await BackForward.handlePopstateEvent({state: "history-1"});

        window.dispatchEvent(new KeyboardEvent("keydown"));

        sinon.assert.notCalled(handler);
      } finally {
        EventListenerRegistry.detachAll();
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // A navigation the browser's history closes may have shown its destination and never
    // mounted it. The restore that follows has no interim patch, so its mount's render is where
    // the restored page appears, and the flag the shown page left must not say otherwise.
    it("forgets a page shown by the navigation it closes", async () => {
      const instanceId = App.instanceId;
      const instanceToken = App.instanceToken;

      const pageSnapshot = {
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "popstate-instance",
        instanceToken: "popstate-instance-token",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-2"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");

      PageTransition.isPageShown = true;

      try {
        await BackForward.handlePopstateEvent({state: "history-2"});

        assert.isFalse(PageTransition.isPageShown);
      } finally {
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // Two presses before the first render both wait for it, and the second is what the visitor did
    // last: the first must not act once the second has begun, whatever its own lookups take.
    it("drops a popstate a later one took over from while it looked up its entry's page", async () => {
      const instanceId = App.instanceId;
      const instanceToken = App.instanceToken;

      const pageSnapshot = {
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "popstate-instance",
        instanceToken: "popstate-instance-token",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-superseded-second"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");
      const reloadStub = sinon.stub(BrowserLocation, "reload");

      BootState.state = "pending";

      try {
        const firstPopstate = BackForward.handlePopstateEvent({
          state: "history-superseded-first",
        });

        const secondPopstate = BackForward.handlePopstateEvent({
          state: "history-superseded-second",
        });

        BootState.state = "rendered";
        BootState.waiters.forEach((waiter) => waiter("rendered"));
        BootState.waiters = [];

        await Promise.all([firstPopstate, secondPopstate]);

        sinon.assert.notCalled(reloadStub);
        assert.equal(PageEpochs.registryEpoch, 1);
      } finally {
        reloadStub.restore();
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // The state a snapshot holds can carry values of struct types whose protocol implementations
    // only the chunks it was taken with have, so it is restored once they are in. A snapshot can be
    // older than the build that serves the app now, and its chunks are named by digest, so the
    // files it names can be gone: the snapshot is then passed over, with the tab left as it was.
    describe("snapshot that names chunks", () => {
      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredFromSnapshot",
      );

      const announce = (digest) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: digest},
        ];

        ScriptRegistry.defineLoaded({});
      };

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      const snapshotChunkScripts = () =>
        Array.from(
          document.head.querySelectorAll(
            'script[src="/hologram/chunk-SNAPSHOT.js"]',
          ),
        );

      // Filed under a history id of its own each time: the handler first saves the page being
      // left under the id it holds, which is the one the last restore went to.
      const seedSnapshot = (
        historyId,
        snapshotPageModule = pageModule,
        scrollPosition = [0, 0],
      ) => {
        const pageSnapshot = {
          chunkDigests: ["SNAPSHOT"],
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "restored-instance",
          instanceToken: "restored-instance-token",
          pageDigest: "restored-1",
          pageModule: snapshotPageModule,
          pageParams: Type.map(),
          scrollPosition: scrollPosition,
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      let consoleErrorStub, fetchPageStub, fetchStub, instanceId, instanceToken;

      beforeEach(() => {
        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        // The tab does not hold the page's code, so the server is asked which bundle serves it,
        // and the mount then waits for that bundle.
        fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-1");
            }

            return Promise.resolve("restored-1");
          });
      });

      afterEach(() => {
        fetchStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        globalThis.Hologram.config.liveReload = false;

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      // The entry's page is asked for the way a navigation asks for one, and goes into the entry
      // that exists already. Nothing of the tab is given up for it.
      it("is passed over, and the entry's page asked for, when one of its chunks fails to load", async () => {
        seedSnapshot("history-chunks-1");

        await BackForward.handlePopstateEvent({state: "history-chunks-1"});

        const [script] = snapshotChunkScripts();

        // The restore is prepared for it, so it is no error.
        assert.deepStrictEqual(
          errorsRaisedLater(() => script.onerror()),
          [],
        );

        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);

        sinon.assert.calledOnce(fetchPageStub);

        const [showPage, _onNotPage, {pagePath}] = fetchPageStub.firstCall.args;

        assert.equal(pagePath, ownUrl());

        const loadNewPageStub = sinon.stub(Navigation, "loadNewPage");
        const payload = {type: "page"};

        try {
          showPage(payload);

          const {hash, pathname, search} = window.location;

          sinon.assert.calledOnceWithExactly(
            loadNewPageStub,
            `${pathname}${search}${hash}`,
            payload,
            0,
            "history-chunks-1",
          );
        } finally {
          loadNewPageStub.restore();
        }
      });

      // The page left is given up by then and still on screen, under the entry of the restored one.
      it("has the entry reloaded, with the notice, when putting it in place raises", async () => {
        seedSnapshot("history-chunks-raising");

        // The answer's promise carries the restore's error.
        fetchStub.callsFake((_pageModule, onSuccess) =>
          onSuccess("restored-1"),
        );

        const reloadStub = sinon.stub(BrowserLocation, "reload");
        const showNoticeStub = sinon.stub(PageFailureNotice, "show");

        const restoreStub = sinon
          .stub(PageMount, "restorePageState")
          .throws(new Error("my restore error"));

        let thrownError = null;

        try {
          const popstate = BackForward.handlePopstateEvent({
            state: "history-chunks-raising",
          }).catch((error) => {
            thrownError = error;
          });

          await flushPromises();
          announce("SNAPSHOT");
          await flushPromises();
          announce("restored-1");
          await popstate;
          await flushPromises();

          // The registry can hold parts of both pages, so nothing of it is saved.
          assert.isTrue(PageTransition.isPageOnItsWay);

          sinon.assert.calledOnce(restoreStub);
          assert.equal(thrownError?.message, "my restore error");
          sinon.assert.calledOnce(reloadStub);
          assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
          sinon.assert.calledOnce(showNoticeStub);
        } finally {
          restoreStub.restore();
          reloadStub.restore();
          showNoticeStub.restore();
          PageTransition.end();
          PageEpochs.deadEpochs.clear();
        }
      });

      // App code can change the query string with no navigation, which leaves the snapshot's params
      // behind it.
      it("has its page asked for at the entry's URL when the query string was replaced", async () => {
        const originalUrl = window.location.href;

        history.replaceState(history.state, "", "/my-page?filter=x");

        try {
          seedSnapshot("history-chunks-replaced-url");

          await BackForward.handlePopstateEvent({
            state: "history-chunks-replaced-url",
          });

          const [script] = snapshotChunkScripts();
          errorsRaisedLater(() => script.onerror());
          await flushPromises();
        } finally {
          history.replaceState(history.state, "", originalUrl);
        }

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(
          fetchPageStub.firstCall.args[2].pagePath,
          "/my-page?filter=x",
        );
      });

      // Taken with code other than the page's current one, which is only asked about where live
      // reload runs.
      it("is passed over, and the entry's page asked for, when it is outdated", async () => {
        globalThis.Hologram.config.liveReload = true;

        sessionStorage.setItem(
          snapshotKeyOf("history-chunks-4"),
          Serializer.serialize(
            {
              chunkDigests: ["SNAPSHOT"],
              componentRegistryEntries: Type.map(),
              identityPeriod: IdentityTracker.period,
              instanceId: "restored-instance",
              instanceToken: "restored-instance-token",
              pageDigest: "outdated-1",
              pageModule: pageModule,
              pageParams: Type.map(),
              runtimeDigest: null,
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url: ownUrl(),
            },
            "client",
          ),
        );

        await BackForward.handlePopstateEvent({state: "history-chunks-4"});
        await flushPromises();

        assert.deepStrictEqual(snapshotChunkScripts(), []);
        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      it("asks for no chunks when the tab has them, and is restored once the page's bundle has loaded", async () => {
        ScriptRegistry.statuses.set("SNAPSHOT", "loaded");
        seedSnapshot("history-chunks-2");

        await BackForward.handlePopstateEvent({state: "history-chunks-2"});
        await flushPromises();

        assert.deepStrictEqual(snapshotChunkScripts(), []);
        assert.strictEqual(App.instanceId, instanceId);

        const mountWhenReadyStub = sinon.stub(PageMount, "mountWhenReady");

        try {
          announce("restored-1");
          await flushPromises();

          sinon.assert.calledOnce(mountWhenReadyStub);
        } finally {
          mountWhenReadyStub.restore();
        }

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.strictEqual(App.instanceToken, "restored-instance-token");
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is restored once its chunks and the page's bundle have loaded", async () => {
        seedSnapshot("history-chunks-3");

        await BackForward.handlePopstateEvent({state: "history-chunks-3"});
        await flushPromises();

        assert.strictEqual(snapshotChunkScripts().length, 1);
        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);

        announce("SNAPSHOT");
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "restored-1",
        ]);

        const mountWhenReadyStub = sinon.stub(PageMount, "mountWhenReady");

        try {
          announce("restored-1");
          await flushPromises();

          sinon.assert.calledOnce(mountWhenReadyStub);
        } finally {
          mountWhenReadyStub.restore();
        }

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.strictEqual(App.instanceToken, "restored-instance-token");
        sinon.assert.notCalled(fetchPageStub);
      });

      // The mount counts the restored page as the one the registry answers for from its start,
      // but the left page's markup, with its bindings, stays on screen until the mount's first
      // render replaces it a frame later. A click on it before that frame must carry the left
      // page's epoch, so that what it dispatches is dropped rather than run against the restored
      // page. The render itself runs with the restored page's epoch, since the inline scripts its
      // patch inserts are the restored page's.
      it("keeps what is on screen on the left page's epoch until the frame of the mount's first render", async () => {
        // A page module of its own, and a history id no other test files a snapshot under (the
        // handler caches the snapshots it reads): the mount registers the module, and the
        // neighbouring tests rely on theirs not being registered.
        const mountedModule = Type.atom(
          "Elixir.Hologram.Test.Fixtures.MountedFromSnapshot",
        );

        const assetPathEntries = AssetPathRegistry.entries;
        let domEpochDuringRender = null;

        const renderStub = sinon
          .stub(PageRender, "render")
          .callsFake(() => (domEpochDuringRender = PageEpochs.domEpoch));

        const scrollToStub = sinon.stub(window, "scrollTo");
        const sseStartStub = sinon.stub(Sse, "start");

        let frame = null;
        window.requestAnimationFrame = (callback) => (frame = callback);
        globalThis.Hologram.assetManifest = {};

        try {
          ScriptRegistry.statuses.set("SNAPSHOT", "loaded");
          seedSnapshot("history-mounted-from-snapshot", mountedModule);

          await BackForward.handlePopstateEvent({
            state: "history-mounted-from-snapshot",
          });

          await flushPromises();

          announce("restored-1");
          await flushPromises();

          assert.isNotNull(frame);
          assert.equal(PageEpochs.registryEpoch, 1);
          assert.equal(PageEpochs.domEpoch, 0);

          // Whatever a navigation left behind, the mount's render is the last thing that reads it.
          PageTransition.isPageShown = true;

          frame();

          assert.equal(domEpochDuringRender, 1);
          assert.equal(PageEpochs.domEpoch, 1);
          assert.isFalse(PageMount.isMounting);
          assert.isFalse(PageTransition.isPageShown);
        } finally {
          delete window.requestAnimationFrame;
          delete globalThis.Hologram.assetManifest;
          AssetPathRegistry.entries = assetPathEntries;
          LiveReload.pageBundleDigests.delete(mountedModule.value);
          PageMount.isMounting = false;
          PageTransition.isPageShown = false;
          renderStub.restore();
          scrollToStub.restore();
          sseStartStub.restore();
        }
      });

      // The restored page's own position is applied in the frame of its first render. A save
      // before then, like the one on unload, is of the restored page, and the document's position
      // is still the left page's.
      it("saves the position the restored page is to be scrolled to, before its first render", async () => {
        const mountedModule = Type.atom(
          "Elixir.Hologram.Test.Fixtures.ScrolledFromSnapshot",
        );

        const assetPathEntries = AssetPathRegistry.entries;
        const renderStub = sinon.stub(PageRender, "render");
        const scrollToStub = sinon.stub(window, "scrollTo");
        const sseStartStub = sinon.stub(Sse, "start");

        let frame = null;
        window.requestAnimationFrame = (callback) => (frame = callback);
        globalThis.Hologram.assetManifest = {};

        try {
          ScriptRegistry.statuses.set("SNAPSHOT", "loaded");
          seedSnapshot(
            "history-scrolled-from-snapshot",
            mountedModule,
            [0, 640],
          );

          await BackForward.handlePopstateEvent({
            state: "history-scrolled-from-snapshot",
          });

          await flushPromises();

          announce("restored-1");
          await flushPromises();

          assert.isNotNull(frame);

          // The seeded record goes, so the record read below is the one the unload writes.
          const snapshotKey = snapshotKeyOf("history-scrolled-from-snapshot");

          sessionStorage.removeItem(snapshotKey);

          Hologram.handleBeforeunloadEvent();

          const savedSnapshot = Deserializer.deserialize(
            sessionStorage.getItem(snapshotKey),
          );

          assert.deepStrictEqual(savedSnapshot.scrollPosition, [0, 640]);

          frame();
        } finally {
          delete window.requestAnimationFrame;
          delete globalThis.Hologram.assetManifest;
          AssetPathRegistry.entries = assetPathEntries;
          LiveReload.pageBundleDigests.delete(mountedModule.value);
          PageMount.isMounting = false;
          PageTransition.isPageShown = false;
          renderStub.restore();
          scrollToStub.restore();
          sseStartStub.restore();
        }
      });
    });

    // Back or Forward in a tab whose document came from another release than the snapshot, after a
    // deploy: the snapshot's state is shaped by the code it was taken with.
    describe("snapshot taken with other code", () => {
      const manifest = {
        "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
        "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
      };

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      const announce = (digest) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: digest},
        ];

        ScriptRegistry.defineLoaded({});
      };

      const snapshotChunkScripts = () =>
        Array.from(
          document.head.querySelectorAll(
            'script[src="/hologram/chunk-OTHER-CODE.js"]',
          ),
        );

      const pageBundleScripts = () =>
        Array.from(
          document.head.querySelectorAll('script[src*="OtherCodePage"]'),
        );

      // Stamped with the code the document runs and the bundle the server serves the page under,
      // but for the given fields.
      const seedSnapshot = (historyId, pageModule, fields = {}) => {
        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(
            {
              chunkDigests: ["OTHER-CODE"],
              chunksDigest: "CHUNKS1",
              componentRegistryEntries: Type.map(),
              dataModelBundleDigest: "MODEL1",
              identityPeriod: IdentityTracker.period,
              instanceId: "restored-instance",
              instanceToken: "restored-instance-token",
              pageDigest: "page-1",
              pageModule: pageModule,
              pageParams: Type.map(),
              runtimeDigest: "RUNTIME1",
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url: ownUrl(),
              ...fields,
            },
            "client",
          ),
        );
      };

      // A page module the tab holds the code of, under bundle page-1: restored and mounted once.
      // Registration lasts, so each test registers a module of its own.
      const registerPage = async (pageModule) => {
        seedSnapshot(`history-register-${pageModule.value}`, pageModule);

        await BackForward.handlePopstateEvent({
          state: `history-register-${pageModule.value}`,
        });

        await flushPromises();

        announce("OTHER-CODE");
        await flushPromises();
        announce("page-1");
        await flushPromises();
        frame();

        frame = null;
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageMount.isMounting = false;
        PageTransition.isPageShown = false;
        fetchPageDigestStub.resetHistory();
        fetchPageStub.resetHistory();
        ScriptRegistry.statuses.delete("OTHER-CODE");

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());
      };

      let assetPathEntries,
        consoleErrorStub,
        fetchPageDigestStub,
        fetchPageStub,
        frame,
        instanceId,
        instanceToken,
        originalAssetManifest,
        originalChunksDigest,
        registeredModules,
        renderStub,
        scrollToStub,
        servedDigest,
        sseStartStub;

      beforeEach(() => {
        assetPathEntries = AssetPathRegistry.entries;
        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        originalAssetManifest = globalThis.Hologram.assetManifest;
        originalChunksDigest = globalThis.Hologram.chunksDigest;
        registeredModules = [];
        servedDigest = "page-1";

        globalThis.Hologram.assetManifest = manifest;
        globalThis.Hologram.chunksDigest = "CHUNKS1";

        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess(servedDigest);
            }

            return Promise.resolve(servedDigest);
          });

        renderStub = sinon.stub(PageRender, "render");
        scrollToStub = sinon.stub(window, "scrollTo");
        sseStartStub = sinon.stub(Sse, "start");

        frame = null;
        window.requestAnimationFrame = (callback) => (frame = callback);
      });

      afterEach(() => {
        delete window.requestAnimationFrame;
        sseStartStub.restore();
        scrollToStub.restore();
        renderStub.restore();
        fetchPageDigestStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();

        for (const pageModule of registeredModules) {
          LiveReload.pageBundleDigests.delete(pageModule.value);
        }

        globalThis.Hologram.assetManifest = originalAssetManifest;
        globalThis.Hologram.chunksDigest = originalChunksDigest;
        AssetPathRegistry.entries = assetPathEntries;
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageMount.isMounting = false;
        PageTransition.isPageShown = false;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      const pageModuleOf = (name) => {
        const pageModule = Type.atom(
          `Elixir.Hologram.Test.Fixtures.OtherCodePage${name}`,
        );

        registeredModules.push(pageModule);

        return pageModule;
      };

      const assertEntryPageAskedFor = () => {
        assert.strictEqual(App.instanceId, instanceId);
        assert.isNull(MountGate.pendingMount);
        assert.deepStrictEqual(snapshotChunkScripts(), []);

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      };

      describe("where live reload runs", () => {
        beforeEach(() => {
          globalThis.Hologram.config.liveReload = true;
        });

        afterEach(() => {
          globalThis.Hologram.config.liveReload = false;
          LiveReload.releasedPages.clear();
        });

        // The server's answer couldn't make such a snapshot fit.
        it("is passed over with no question to the server when taken with another runtime", async () => {
          const pageModule = pageModuleOf("OtherRuntimeLiveReload");

          seedSnapshot("history-other-runtime-live-reload", pageModule, {
            runtimeDigest: "RUNTIME0",
          });

          await BackForward.handlePopstateEvent({
            state: "history-other-runtime-live-reload",
          });

          await flushPromises();

          assertEntryPageAskedFor();
          sinon.assert.notCalled(fetchPageDigestStub);
        });

        it("is passed over when a live reload let go of the page's scripts", async () => {
          const pageModule = pageModuleOf("ReleasedAnswered");

          await registerPage(pageModule);
          LiveReload.releasedPages.add(pageModule.value);

          seedSnapshot("history-released-answered", pageModule);

          await BackForward.handlePopstateEvent({
            state: "history-released-answered",
          });

          await flushPromises();

          assertEntryPageAskedFor();
          sinon.assert.calledOnce(fetchPageDigestStub);
        });

        it("is restored when a live reload let go of the page's scripts and the server gives no answer", async () => {
          const pageModule = pageModuleOf("ReleasedNoAnswer");

          await registerPage(pageModule);
          LiveReload.releasedPages.add(pageModule.value);

          fetchPageDigestStub.callsFake(() =>
            Promise.reject(new Error("Request timeout")),
          );

          seedSnapshot("history-released-no-answer", pageModule);

          const restoring = BackForward.handlePopstateEvent({
            state: "history-released-no-answer",
          });

          await flushPromises();
          announce("OTHER-CODE");
          await restoring;

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.strictEqual(App.instanceToken, "restored-instance-token");
          sinon.assert.calledOnce(fetchPageDigestStub);
          sinon.assert.notCalled(fetchPageStub);
        });
      });

      it("is passed over, and the entry's page asked for, when the tab holds another bundle of a page it has the code of", async () => {
        const pageModule = pageModuleOf("RegisteredOtherBundle");

        await registerPage(pageModule);

        seedSnapshot("history-registered-other-bundle", pageModule, {
          pageDigest: "page-0",
        });

        await BackForward.handlePopstateEvent({
          state: "history-registered-other-bundle",
        });

        await flushPromises();

        assertEntryPageAskedFor();
        sinon.assert.notCalled(fetchPageDigestStub);
      });

      it("is restored at once, with no question to the server, when the tab holds the bundle it was taken with", async () => {
        const pageModule = pageModuleOf("RegisteredSameBundle");

        await registerPage(pageModule);

        seedSnapshot("history-registered-same-bundle", pageModule);

        // The handler waits for the snapshot's chunks.
        const restoring = BackForward.handlePopstateEvent({
          state: "history-registered-same-bundle",
        });

        await flushPromises();

        assert.strictEqual(snapshotChunkScripts().length, 1);

        announce("OTHER-CODE");
        await restoring;

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.strictEqual(App.instanceToken, "restored-instance-token");

        // Nothing to wait for, so the page mounts right away, with its first render in the frame.
        assert.isNotNull(frame);
        frame();

        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is passed over, and the entry's page asked for, when the server serves the page under another bundle", async () => {
        const pageModule = pageModuleOf("UnregisteredOtherBundle");
        servedDigest = "page-2";

        seedSnapshot("history-unregistered-other-bundle", pageModule);

        await BackForward.handlePopstateEvent({
          state: "history-unregistered-other-bundle",
        });

        await flushPromises();

        assertEntryPageAskedFor();
        sinon.assert.calledOnce(fetchPageDigestStub);
        assert.deepStrictEqual(pageBundleScripts(), []);
        assert.isNull(LiveReload.heldPageDigest(pageModule));
      });

      it("is restored when the server serves the page under the bundle it was taken with", async () => {
        const pageModule = pageModuleOf("UnregisteredSameBundle");

        seedSnapshot("history-unregistered-same-bundle", pageModule);

        await BackForward.handlePopstateEvent({
          state: "history-unregistered-same-bundle",
        });

        await flushPromises();

        assert.strictEqual(snapshotChunkScripts().length, 1);
        assert.strictEqual(pageBundleScripts().length, 1);

        announce("OTHER-CODE");
        await flushPromises();

        assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
          "page-1",
        ]);

        announce("page-1");
        await flushPromises();

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.strictEqual(App.instanceToken, "restored-instance-token");

        sinon.assert.notCalled(fetchPageStub);
      });

      // The socket is down, the answer timed out, or the server's lookup failed, the page being one
      // a deploy removed or renamed. The stub fails the way Connection.sendRequest does: the
      // failure callback runs and the promise rejects.
      describe("when the server can't name the page's bundle", () => {
        let reloadStub;

        beforeEach(() => {
          reloadStub = sinon.stub(BrowserLocation, "reload");
        });

        afterEach(() => {
          reloadStub.restore();
        });

        const failWith = (beforeFail = () => null) =>
          fetchPageDigestStub.callsFake((_pageModule, _onSuccess, onFail) => {
            beforeFail();
            onFail();

            return Promise.reject(new Error("Request failed"));
          });

        it("loads the entry afresh", async () => {
          const pageModule = pageModuleOf("UnregisteredLookupFailed");

          failWith();
          seedSnapshot("history-lookup-failed", pageModule);

          await BackForward.handlePopstateEvent({
            state: "history-lookup-failed",
          });
          await flushPromises();

          const epoch = PageEpochs.registryEpoch;

          try {
            sinon.assert.calledOnce(reloadStub);
            assert.isTrue(PageEpochs.deadEpochs.has(epoch));
          } finally {
            PageEpochs.deadEpochs.delete(epoch);
          }

          assert.strictEqual(App.instanceId, instanceId);
          assert.deepStrictEqual(snapshotChunkScripts(), []);
          assert.deepStrictEqual(pageBundleScripts(), []);
          sinon.assert.notCalled(fetchPageStub);
        });

        it("leaves the tab alone when a later navigation took over meanwhile", async () => {
          const pageModule = pageModuleOf("UnregisteredLookupFailedSuperseded");

          failWith(() => {
            PageEpochs.registryEpoch += 1;
          });

          seedSnapshot("history-lookup-failed-superseded", pageModule);

          await BackForward.handlePopstateEvent({
            state: "history-lookup-failed-superseded",
          });

          await flushPromises();

          sinon.assert.notCalled(reloadStub);
          sinon.assert.notCalled(fetchPageStub);
          assert.isFalse(
            PageEpochs.deadEpochs.has(PageEpochs.registryEpoch - 1),
          );
          assert.strictEqual(App.instanceId, instanceId);
        });
      });
    });

    // The browser left the document's entry before the runtime listened, and the entry's id isn't
    // known, so the page has no entry to be saved under.
    describe("page whose entry's id isn't known", () => {
      let consoleErrorStub,
        originalHistoryId,
        originalPagePath,
        reloadStub,
        replaceStateStub,
        serializeSpy;

      beforeEach(() => {
        originalHistoryId = BackForward.historyId;
        BackForward.historyId = null;

        originalPagePath = BackForward.pagePath;
        BackForward.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(BrowserLocation, "reload");
        replaceStateStub = sinon.stub(history, "replaceState");
        serializeSpy = sinon.spy(Serializer, "serialize");
      });

      afterEach(() => {
        serializeSpy.restore();
        replaceStateStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();

        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      it("saves nothing for the page it leaves", async () => {
        // A page is on screen and none is on its way, so only the missing id keeps it from being
        // saved.
        PageTransition.isPageOnItsWay = false;

        sinon
          .stub(MountedPage, "module")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        try {
          await BackForward.handlePopstateEvent({state: "history-other-entry"});
        } finally {
          MountedPage.module.restore();
        }

        const snapshotKeys = Object.keys(sessionStorage).filter((key) =>
          key.startsWith("hologram_page_snapshot_"),
        );

        sinon.assert.notCalled(serializeSpy);
        assert.deepStrictEqual(snapshotKeys, []);
        sinon.assert.calledOnce(reloadStub);
      });

      it("reloads an entry with no id under another path", async () => {
        BackForward.pagePath = "/my-document-path";

        await BackForward.handlePopstateEvent({state: null});

        sinon.assert.calledOnce(reloadStub);
      });

      it("leaves an entry with no id under the page's path as it is", async () => {
        await BackForward.handlePopstateEvent({state: null});

        sinon.assert.notCalled(replaceStateStub);
        sinon.assert.notCalled(reloadStub);
        assert.equal(PageEpochs.registryEpoch, 0);
      });
    });

    // The browser left the document's entry before the runtime started, and the entry's id isn't
    // known, so the page was given a new id, and the entry is listed with it.
    describe("entry the tab left untagged", () => {
      let consoleErrorStub,
        fetchStub,
        originalHistoryId,
        originalPagePath,
        reloadStub,
        replaceStateStub;

      // The tab keeps the copies in memory for the whole run, so each test has entries of its own.
      const seedSnapshot = (historyId) => {
        const pageSnapshot = {
          componentRegistryEntries: Type.map(),
          identityPeriod: IdentityTracker.period,
          instanceId: "untagged-entry-instance",
          instanceToken: "untagged-entry-instance-token",
          pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.Module7"),
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // As a document that started on another entry listed it.
      const listEntry = (
        entryKey,
        pageId,
        address = window.location.pathname,
      ) => {
        sessionStorage.setItem(
          "hologram_untagged_entries",
          JSON.stringify({[entryKey]: {address: address, pageId: pageId}}),
        );

        BackForward.loadUntaggedEntries();
      };

      const storedList = () =>
        sessionStorage.getItem("hologram_untagged_entries");

      const stubCurrentEntry = (key) => {
        globalThis.navigation = {currentEntry: {key: key}};
      };

      beforeEach(() => {
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
        BackForward.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        fetchStub = sinon.stub(Client, "fetchPageDigest");
        reloadStub = sinon.stub(BrowserLocation, "reload");
        replaceStateStub = sinon.stub(history, "replaceState");
      });

      afterEach(() => {
        replaceStateStub.restore();
        reloadStub.restore();
        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        delete globalThis.navigation;

        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        BackForward.untaggedEntries = new Map();
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      // The page on screen is one a link from the listed page went to, which has an id of its own.
      it("tags the entry with the id its page was given when the browser returns to it, and restores the copy under that id", async () => {
        BackForward.historyId = "history-untagged-link-1";
        seedSnapshot("history-untagged-page-1");
        listEntry("key-untagged-1", "history-untagged-page-1");
        stubCurrentEntry("key-untagged-1");

        await BackForward.handlePopstateEvent({state: null});

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-untagged-page-1",
          null,
        );

        assert.equal(BackForward.untaggedEntries.size, 0);
        assert.isNull(storedList());
        sinon.assert.calledOnce(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("leaves the page on screen as it is when it is the entry's", async () => {
        BackForward.historyId = "history-untagged-page-2";
        listEntry("key-untagged-2", "history-untagged-page-2");
        stubCurrentEntry("key-untagged-2");

        await BackForward.handlePopstateEvent({state: null});

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-untagged-page-2",
          null,
        );

        assert.equal(BackForward.historyId, "history-untagged-page-2");
        assert.equal(BackForward.untaggedEntries.size, 0);
        assert.isNull(storedList());
        assert.equal(PageEpochs.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("tags the entry once the first render settles, when the browser returned to it before", async () => {
        BootState.state = "pending";
        BackForward.historyId = "history-untagged-page-3";
        listEntry("key-untagged-3", "history-untagged-page-3");
        stubCurrentEntry("key-untagged-3");

        const popstate = BackForward.handlePopstateEvent({state: null});

        sinon.assert.notCalled(replaceStateStub);

        BootState.state = "rendered";
        BootState.waiters.forEach((waiter) => waiter("rendered"));
        BootState.waiters = [];

        await popstate;

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-untagged-page-3",
          null,
        );

        assert.equal(BackForward.untaggedEntries.size, 0);
      });

      it("keeps the entry listed when the browser goes to another entry", async () => {
        BackForward.historyId = "history-untagged-link-4";
        listEntry("key-untagged-4", "history-untagged-page-4");
        stubCurrentEntry("key-other-entry");

        await BackForward.handlePopstateEvent({
          state: "history-untagged-other-4",
        });

        assert.deepStrictEqual(
          BackForward.untaggedEntries.get("key-untagged-4"),
          {
            pageId: "history-untagged-page-4",
            address: window.location.pathname,
          },
        );

        assert.isNotNull(storedList());

        sinon.assert.neverCalledWith(
          replaceStateStub,
          "history-untagged-page-4",
        );
      });

      // The browser moved again before the popstate was handled.
      it("keeps the entry listed when the browser is on another entry by the time the popstate is handled", async () => {
        BackForward.historyId = "history-untagged-link-5";
        listEntry("key-untagged-5", "history-untagged-page-5");

        const entryKeys = ["key-untagged-5", "key-other-entry"];

        globalThis.navigation = {
          get currentEntry() {
            return {
              key: entryKeys.length > 1 ? entryKeys.shift() : entryKeys[0],
            };
          },
        };

        BootState.state = "pending";

        const popstate = BackForward.handlePopstateEvent({
          state: "history-untagged-old-5",
        });

        BootState.state = "rendered";
        BootState.waiters.forEach((waiter) => waiter("rendered"));
        BootState.waiters = [];

        await popstate;

        assert.isTrue(BackForward.untaggedEntries.has("key-untagged-5"));
        assert.isNotNull(storedList());

        sinon.assert.neverCalledWith(
          replaceStateStub,
          "history-untagged-page-5",
        );
      });

      // App code pushed another entry while the popstate waited for the first render.
      it("doesn't restore the entry's copy when the browser is on another entry by the time the first render settles", async () => {
        BackForward.historyId = "history-untagged-link-8";
        seedSnapshot("history-untagged-old-8");
        stubCurrentEntry("key-untagged-8");
        BootState.state = "pending";

        const popstate = BackForward.handlePopstateEvent({
          state: "history-untagged-old-8",
        });

        stubCurrentEntry("key-pushed-8");

        BootState.state = "rendered";
        BootState.waiters.forEach((waiter) => waiter("rendered"));
        BootState.waiters = [];

        await popstate;

        assert.equal(BackForward.historyId, "history-untagged-link-8");
        assert.equal(PageEpochs.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("doesn't restore the entry's copy when the address changed by the time the first render settles, in a browser without entry keys", async () => {
        const originalUrl = window.location.href;

        BackForward.historyId = "history-untagged-link-9";
        seedSnapshot("history-untagged-old-9");
        BootState.state = "pending";

        try {
          const popstate = BackForward.handlePopstateEvent({
            state: "history-untagged-old-9",
          });

          replaceStateStub.wrappedMethod.call(
            history,
            null,
            "",
            "/untagged-pushed-9",
          );

          BootState.state = "rendered";
          BootState.waiters.forEach((waiter) => waiter("rendered"));
          BootState.waiters = [];

          await popstate;

          assert.equal(BackForward.historyId, "history-untagged-link-9");
          assert.equal(PageEpochs.registryEpoch, 0);
          sinon.assert.notCalled(fetchStub);
          sinon.assert.notCalled(reloadStub);
        } finally {
          replaceStateStub.wrappedMethod.call(history, null, "", originalUrl);
        }
      });

      // App code replaced the entry while the popstate waited, keeping its key for another page.
      it("drops the entry when its path changed while the popstate waited for the first render", async () => {
        const originalUrl = window.location.href;

        BootState.state = "pending";
        BackForward.historyId = "history-untagged-link-7";
        listEntry("key-untagged-7", "history-untagged-page-7");
        stubCurrentEntry("key-untagged-7");

        try {
          const popstate = BackForward.handlePopstateEvent({
            state: "history-untagged-old-7",
          });

          replaceStateStub.wrappedMethod.call(
            history,
            null,
            "",
            "/untagged-replaced-7",
          );

          BootState.state = "rendered";
          BootState.waiters.forEach((waiter) => waiter("rendered"));
          BootState.waiters = [];

          await popstate;

          assert.equal(BackForward.untaggedEntries.size, 0);
          assert.isNull(storedList());

          sinon.assert.neverCalledWith(
            replaceStateStub,
            "history-untagged-page-7",
          );

          sinon.assert.calledOnce(reloadStub);
        } finally {
          replaceStateStub.wrappedMethod.call(history, null, "", originalUrl);
        }
      });

      // App code gave the entry a state of its own while the popstate waited, keeping its key and path.
      it("drops the entry without tagging it when its state changed while the popstate waited for the first render", async () => {
        const originalState = history.state;

        BootState.state = "pending";
        BackForward.historyId = "history-untagged-link-10";
        listEntry("key-untagged-10", "history-untagged-page-10");
        stubCurrentEntry("key-untagged-10");

        try {
          const popstate = BackForward.handlePopstateEvent({
            state: originalState,
          });

          replaceStateStub.wrappedMethod.call(history, "app-state-10", "");

          BootState.state = "rendered";
          BootState.waiters.forEach((waiter) => waiter("rendered"));
          BootState.waiters = [];

          await popstate;

          assert.equal(history.state, "app-state-10");
          assert.equal(BackForward.untaggedEntries.size, 0);
          assert.isNull(storedList());

          sinon.assert.neverCalledWith(
            replaceStateStub,
            "history-untagged-page-10",
          );
        } finally {
          replaceStateStub.wrappedMethod.call(history, originalState, "");
        }
      });

      // A navigation that replaced the entry, as location.replace does, kept its key for another
      // page, which the entry now shows.
      it("drops the entry when its path is no longer the one it was listed with", async () => {
        BackForward.historyId = "history-untagged-replaced-6";
        listEntry("key-untagged-6", "history-untagged-page-6", "/other-path");
        stubCurrentEntry("key-untagged-6");

        await BackForward.handlePopstateEvent({
          state: "history-untagged-replaced-6",
        });

        assert.equal(BackForward.untaggedEntries.size, 0);
        assert.isNull(storedList());

        sinon.assert.neverCalledWith(
          replaceStateStub,
          "history-untagged-page-6",
        );
      });

      // The page was hidden, and the browser kept it in its back/forward cache while other
      // documents of the tab changed the list.
      describe("list changed while the page was hidden", () => {
        afterEach(() => {
          BackForward.untaggedEntriesMayBeStale = false;
        });

        const otherRow = {
          pageId: "history-untagged-other-page",
          address: "/other-path",
        };

        it("keeps an entry another document listed", async () => {
          BackForward.historyId = "history-untagged-page-7";
          listEntry("key-untagged-7", "history-untagged-page-7");
          BackForward.untaggedEntriesMayBeStale = true;

          sessionStorage.setItem(
            "hologram_untagged_entries",
            JSON.stringify({
              "key-other-document-7": otherRow,
              "key-untagged-7": {
                pageId: "history-untagged-page-7",
                address: window.location.pathname,
              },
            }),
          );

          stubCurrentEntry("key-untagged-7");

          await BackForward.handlePopstateEvent({state: null});

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-untagged-page-7",
            null,
          );

          assert.deepStrictEqual(
            BackForward.untaggedEntries,
            new Map([["key-other-document-7", otherRow]]),
          );

          assert.deepStrictEqual(JSON.parse(storedList()), {
            "key-other-document-7": otherRow,
          });

          assert.isFalse(BackForward.untaggedEntriesMayBeStale);
        });

        // A later document loaded for the entry tagged it and dropped it from the list.
        it("leaves an entry another document dropped", async () => {
          BackForward.historyId = "history-untagged-link-8";
          listEntry("key-untagged-8", "history-untagged-page-8");
          BackForward.untaggedEntriesMayBeStale = true;
          sessionStorage.removeItem("hologram_untagged_entries");
          stubCurrentEntry("key-untagged-8");

          await BackForward.handlePopstateEvent({
            state: "history-untagged-page-8",
          });

          sinon.assert.neverCalledWith(
            replaceStateStub,
            "history-untagged-page-8",
          );

          assert.equal(BackForward.untaggedEntries.size, 0);
        });

        it("keeps the list in memory when the read fails", async () => {
          BackForward.historyId = "history-untagged-link-9";
          seedSnapshot("history-untagged-page-9");
          listEntry("key-untagged-9", "history-untagged-page-9");
          BackForward.untaggedEntriesMayBeStale = true;
          stubCurrentEntry("key-untagged-9");

          const getItemStub = sinon
            .stub(Object.getPrototypeOf(sessionStorage), "getItem")
            .callThrough();

          getItemStub
            .withArgs("hologram_untagged_entries")
            .throws(new Error("denied"));

          try {
            await BackForward.handlePopstateEvent({state: null});
          } finally {
            getItemStub.restore();
          }

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-untagged-page-9",
            null,
          );

          assert.equal(BackForward.untaggedEntries.size, 0);
        });

        // The storage lacks the drop of the entry, which a read would undo.
        it("keeps the list in memory when its last write failed", async () => {
          BackForward.historyId = "history-untagged-page-10";
          listEntry("key-untagged-10", "history-untagged-page-10");
          stubCurrentEntry("key-untagged-10");

          const removeItemStub = sinon
            .stub(Object.getPrototypeOf(sessionStorage), "removeItem")
            .throws(new Error("denied"));

          try {
            await BackForward.handlePopstateEvent({state: null});
          } finally {
            removeItemStub.restore();
          }

          BackForward.untaggedEntriesMayBeStale = true;

          await BackForward.handlePopstateEvent({
            state: "history-untagged-page-10",
          });

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-untagged-page-10",
            null,
          );

          assert.equal(BackForward.untaggedEntries.size, 0);
          assert.isNotNull(storedList());
        });
      });
    });

    // A Back or Forward that came before the runtime started, found by the address the document was
    // loaded from (see BackForward.takeOverPopstates).
    describe("press found by address", () => {
      let consoleErrorStub, reloadStub, replaceLocationStub;

      beforeEach(() => {
        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(BrowserLocation, "reload");

        replaceLocationStub = sinon.stub(BrowserLocation, "replace");
      });

      afterEach(() => {
        replaceLocationStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();
        sessionStorage.removeItem("hologram_reload_note");
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      // Without the note the reload would be checked again, and a script's push taken for a press
      // would load the page over and over. A replace isn't checked, but doesn't load an entry whose
      // URL has a fragment.
      it("reloads an entry with nothing saved, with a note that the reload is no move", async () => {
        await BackForward.handlePopstateEvent({
          isFoundByAddress: true,
          state: "history-found-by-address",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(replaceLocationStub);

        assert.equal(
          sessionStorage.getItem("hologram_reload_note"),
          window.location.href,
        );
      });

      it("reloads an entry with nothing saved with no note when the press wasn't found by address", async () => {
        await BackForward.handlePopstateEvent({
          isFoundByAddress: false,
          state: "history-found-by-key",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(replaceLocationStub);
        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });

      it("loads an entry with nothing saved through a replace when the note can't be stored", async () => {
        const setItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .throws(new DOMException("Access denied", "SecurityError"));

        try {
          await BackForward.handlePopstateEvent({
            isFoundByAddress: true,
            state: "history-found-by-address",
          });
        } finally {
          setItemStub.restore();
        }

        sinon.assert.calledOnceWithExactly(
          replaceLocationStub,
          window.location.href,
        );

        sinon.assert.notCalled(reloadStub);
      });
    });

    // The browser fires popstate for a jump to a #fragment too, with an entry it made for it and
    // gave no id.
    describe("entry the browser made for a #fragment", () => {
      const pageModule = Type.alias("Hologram.Test.Fixtures.FragmentPage");

      let consoleErrorStub,
        originalHistoryId,
        originalPagePath,
        pageModuleStub,
        replaceStateStub,
        serializeSpy;

      beforeEach(() => {
        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-fragment-page";

        // The browser's entry for a #fragment keeps the page's path.
        originalPagePath = BackForward.pagePath;
        BackForward.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        replaceStateStub = sinon.stub(history, "replaceState");

        // A page is on screen and no navigation's page is on its way, so leaving it saves it.
        pageModuleStub = sinon.stub(MountedPage, "module").returns(pageModule);

        PageTransition.isPageOnItsWay = false;

        // A page that is left is saved first, so a save means the handler left the page.
        serializeSpy = sinon.spy(Serializer, "serialize");
      });

      afterEach(() => {
        serializeSpy.restore();
        pageModuleStub.restore();
        replaceStateStub.restore();
        consoleErrorStub.restore();

        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        PageEpochs.domEpoch = 0;
        PageMount.isMounting = false;
        PageEpochs.registryEpoch = 0;
      });

      it("takes the id of the page on screen, and the page stays as it is", async () => {
        await BackForward.handlePopstateEvent({state: null});

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-fragment-page",
          null,
        );

        sinon.assert.notCalled(serializeSpy);
        assert.equal(PageEpochs.registryEpoch, 0);
      });

      it("leaves the page as it is on Back or Forward between #fragments of the page on screen", async () => {
        await BackForward.handlePopstateEvent({state: "history-fragment-page"});

        sinon.assert.notCalled(replaceStateStub);
        sinon.assert.notCalled(serializeSpy);
        assert.equal(PageEpochs.registryEpoch, 0);
      });

      // The page on screen is then giving way to another, whose id the history id does not hold
      // yet: going back to it is a navigation of its own.
      it("is not left alone while a navigation is under way", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");

        // A restore that has been decided on and is not mounted yet.
        PageEpochs.registryEpoch = 1;

        try {
          await BackForward.handlePopstateEvent({
            state: "history-fragment-page",
          });

          sinon.assert.calledOnce(serializeSpy);
          sinon.assert.calledOnce(fetchPageStub);
          assert.isAbove(PageEpochs.registryEpoch, 1);
        } finally {
          fetchPageStub.restore();
          sessionStorage.clear();
        }
      });

      // The page on screen is giving way to another, so an entry with no id cannot be one the
      // browser made for it.
      it("reloads an entry with no id while a navigation is under way", async () => {
        const reloadStub = sinon.stub(BrowserLocation, "reload");

        // A restore that has been decided on and is not mounted yet.
        PageEpochs.registryEpoch = 1;

        try {
          await BackForward.handlePopstateEvent({state: null});

          sinon.assert.notCalled(replaceStateStub);
          sinon.assert.calledOnce(reloadStub);
        } finally {
          reloadStub.restore();
          sessionStorage.clear();
        }
      });

      it("is not left alone while the page is mounting", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");
        PageMount.isMounting = true;

        try {
          await BackForward.handlePopstateEvent({
            state: "history-fragment-page",
          });

          sinon.assert.calledOnce(serializeSpy);
        } finally {
          fetchPageStub.restore();
          sessionStorage.clear();
        }
      });

      // Until a popstate's handler advances the epoch, the browser is on the entry it went to while
      // the history id still names the page being left. Forward back to that page in this window
      // must not be taken for a move between its #fragments.
      it("is not left alone while another popstate is deciding what to show", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");
        const reloadStub = sinon.stub(BrowserLocation, "reload");

        try {
          const first = BackForward.handlePopstateEvent({
            state: "history-other",
          });

          const second = BackForward.handlePopstateEvent({
            state: "history-fragment-page",
          });

          await Promise.all([first, second]);

          sinon.assert.calledTwice(serializeSpy);
        } finally {
          reloadStub.restore();
          fetchPageStub.restore();
          sessionStorage.clear();
        }
      });
    });

    // Every entry the tab has left after its page mounted has a snapshot, so one with none is an
    // entry whose snapshot could not be read back, or one left before its page mounted, and the
    // state the document was loaded with is no stand-in for it.
    it("reloads an entry that has no snapshot", async () => {
      const consoleErrorStub = sinon.stub(console, "error");
      const fetchPageStub = sinon.stub(Client, "fetchPage");
      const reloadStub = sinon.stub(BrowserLocation, "reload");

      try {
        await BackForward.handlePopstateEvent({
          state: "history-without-snapshot",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageStub);
      } finally {
        reloadStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // The document is still there until the reload goes through, and the page being left mustn't
    // mount under the entry's URL meanwhile.
    it("gives up the mount that waits for the page being left when the entry has no snapshot", async () => {
      const consoleErrorStub = sinon.stub(console, "error");
      const reloadStub = sinon.stub(BrowserLocation, "reload");
      const mount = sinon.stub();

      ScriptRegistry.markRequested([
        {digest: "left-page", path: "/hologram/page-Left-left-page.js"},
      ]);

      MountGate.require(["left-page"]);
      MountGate.mountWhenReady(mount);

      try {
        await BackForward.handlePopstateEvent({
          state: "history-without-snapshot",
        });

        sinon.assert.calledOnce(reloadStub);
        assert.isNull(MountGate.pendingMount);

        errorsRaisedLater(() => ScriptRegistry.markFailed("left-page"));
        await waitForEventLoop();

        assert.equal(PageCodeRetry.entries.size, 0);
        sinon.assert.notCalled(mount);
      } finally {
        reloadStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        MountGate.cancel();
        MountGate.require([]);
        ScriptRegistry.statuses.delete("left-page");
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // One corrupt stored snapshot would otherwise break Back for its entry for good.
    it("reloads an entry whose stored snapshot can't be read back", async () => {
      const consoleErrorStub = sinon.stub(console, "error");
      const fetchPageStub = sinon.stub(Client, "fetchPage");
      const reloadStub = sinon.stub(BrowserLocation, "reload");

      sessionStorage.setItem(
        snapshotKeyOf("history-corrupt-snapshot"),
        "not a serialized snapshot",
      );

      try {
        await BackForward.handlePopstateEvent({
          state: "history-corrupt-snapshot",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageStub);

        sinon.assert.calledWith(
          consoleErrorStub,
          "Failed to restore page snapshot from session storage:",
        );
      } finally {
        reloadStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      }
    });

    // An entry's id alone does not name its page: the same id can stand under several URLs.
    describe("URL a snapshot is kept under", () => {
      const leftPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.PageLeftUnderUrl",
      );

      const restoredPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredUnderUrl",
      );

      // Where the browser is, with no popstate fired.
      const moveTo = (url, state = null) =>
        history.replaceState(state, null, url);

      const seedSnapshot = (key, url) =>
        sessionStorage.setItem(
          key,
          Serializer.serialize(
            {
              chunkDigests: [],
              componentRegistryEntries: Type.map(),
              identityPeriod: IdentityTracker.period,
              instanceId: "restored-instance",
              instanceToken: "restored-instance-token",
              pageDigest: "restored-under-url-1",
              pageModule: restoredPageModule,
              pageParams: Type.map(),
              scrollPosition: [0, 0],
              subscriptionReceipts: [],
              url,
            },
            "client",
          ),
        );

      // The snapshot saved under the given entry and URL. jsdom has no OPFS, so saves go to session
      // storage.
      const savedSnapshot = (historyId, url) => {
        const serialized = sessionStorage.getItem(
          PageSnapshots.key(historyId, url),
        );

        return serialized === null
          ? null
          : Deserializer.deserialize(serialized);
      };

      const savedCount = () =>
        Object.keys(sessionStorage).filter((key) =>
          key.startsWith("hologram_page_snapshot_"),
        ).length;

      let consoleErrorStub,
        fetchPageDigestStub,
        instanceId,
        instanceToken,
        mountWhenReadyStub,
        originalHistoryId,
        originalPagePath,
        originalState,
        originalUrl,
        pageModuleStub,
        reloadStub;

      beforeEach(() => {
        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
        originalState = history.state;
        originalUrl = window.location.href;

        consoleErrorStub = sinon.stub(console, "error");
        reloadStub = sinon.stub(BrowserLocation, "reload");

        // The page's bundle is in, so the snapshot is restored, and the mount is left out.
        ScriptRegistry.statuses.set("restored-under-url-1", "loaded");
        mountWhenReadyStub = sinon.stub(PageMount, "mountWhenReady");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            onSuccess("restored-under-url-1");
            return Promise.resolve("restored-under-url-1");
          });

        // A page is on screen and no navigation's page is on its way, so leaving it saves it.
        pageModuleStub = sinon
          .stub(MountedPage, "module")
          .returns(leftPageModule);

        PageTransition.isPageOnItsWay = false;

        sessionStorage.clear();

        moveTo("/left?tab=1");
        BackForward.pagePath = "/left";
        BackForward.pageUrl = "/left?tab=1";
      });

      afterEach(() => {
        pageModuleStub.restore();
        mountWhenReadyStub.restore();
        fetchPageDigestStub.restore();
        reloadStub.restore();
        consoleErrorStub.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(restoredPageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        history.replaceState(originalState, null, originalUrl);

        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PageEpochs.domEpoch = 0;
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        PageEpochs.registryEpoch = 0;
      });

      it("is the address bar's, and is kept in the snapshot", () => {
        BackForward.historyId = "history-url-1";

        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-1", "/left?tab=1").url,
          "/left?tab=1",
        );
      });

      it("is the address bar's when app code changed it with no popstate", () => {
        BackForward.historyId = "history-url-2";
        moveTo("/left?filter=x");

        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-2", "/left?filter=x").url,
          "/left?filter=x",
        );

        assert.equal(BackForward.pageUrl, "/left?filter=x");
      });

      it("is the page's when the browser has gone back or forward to another page's entry", async () => {
        BackForward.historyId = "history-url-3";
        moveTo("/destination", "history-url-elsewhere-3");

        await BackForward.handlePopstateEvent({
          state: "history-url-elsewhere-3",
        });

        assert.equal(
          savedSnapshot("history-url-3", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      it("has no popstate to come once the popstate has come", async () => {
        BackForward.historyId = "history-url-16";
        BackForward.isPopstateComing = true;
        moveTo("/destination", "history-url-elsewhere-16");

        await BackForward.handlePopstateEvent({
          state: "history-url-elsewhere-16",
        });

        assert.isFalse(BackForward.isPageAtLocation);
        assert.isFalse(BackForward.isPopstateComing);
      });

      // The document a popstate reloads is left on the entry's URL.
      it("is the page's on a beforeunload after the browser went to another page's entry", async () => {
        BackForward.historyId = "history-url-4";
        moveTo("/destination", "history-url-elsewhere-4");

        await BackForward.handlePopstateEvent({
          state: "history-url-elsewhere-4",
        });

        sessionStorage.clear();
        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-4", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      it("is the page's on a beforeunload of a tab the server stopped serving, after the browser went to another page's entry", async () => {
        const originalDataLayer = Hologram.dataLayer;

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: sinon.stub().resolves(null),
          stopped: () => true,
        };

        BackForward.historyId = "history-url-5";
        moveTo("/destination", "history-url-elsewhere-5");

        try {
          await BackForward.handlePopstateEvent({
            state: "history-url-elsewhere-5",
          });

          Hologram.handleBeforeunloadEvent();
        } finally {
          Hologram.dataLayer = originalDataLayer;
        }

        assert.equal(
          savedSnapshot("history-url-5", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      it("is the entry's once the browser went to an entry with no state the page stays on", async () => {
        BackForward.historyId = "history-url-6";
        moveTo("/left?tab=2");

        await BackForward.handlePopstateEvent({state: null});

        assert.isTrue(BackForward.isPageAtLocation);
        assert.equal(BackForward.pageUrl, "/left?tab=2");

        // The next Back, to another page's entry.
        moveTo("/destination", "history-url-elsewhere-6");
        await BackForward.handlePopstateEvent({
          state: "history-url-elsewhere-6",
        });

        assert.equal(
          savedSnapshot("history-url-6", "/left?tab=2").url,
          "/left?tab=2",
        );

        assert.equal(savedCount(), 1);
      });

      it("is the entry's once the browser went to an entry with the page's id", async () => {
        BackForward.historyId = "history-url-7";
        moveTo("/left?tab=2", "history-url-7");

        await BackForward.handlePopstateEvent({state: "history-url-7"});

        assert.isTrue(BackForward.isPageAtLocation);
        assert.equal(BackForward.pageUrl, "/left?tab=2");

        // The next Back, to another page's entry.
        moveTo("/destination", "history-url-elsewhere-7");
        await BackForward.handlePopstateEvent({
          state: "history-url-elsewhere-7",
        });

        assert.equal(
          savedSnapshot("history-url-7", "/left?tab=2").url,
          "/left?tab=2",
        );

        assert.equal(savedCount(), 1);
      });

      it("finds the entry's snapshot, and becomes the page's", async () => {
        BackForward.historyId = "history-url-8";

        seedSnapshot(
          PageSnapshots.key("history-url-restored-8", "/restored?tab=1"),
          "/restored?tab=1",
        );

        moveTo("/restored?tab=1", "history-url-restored-8");
        await BackForward.handlePopstateEvent({
          state: "history-url-restored-8",
        });
        await waitForEventLoop();

        sinon.assert.notCalled(reloadStub);
        assert.equal(App.instanceId, "restored-instance");
        assert.equal(App.instanceToken, "restored-instance-token");
        assert.isTrue(BackForward.isPageAtLocation);
        assert.equal(BackForward.pageUrl, "/restored?tab=1");
      });

      it("finds nothing for an entry whose id has a snapshot only under another query string", async () => {
        BackForward.historyId = "history-url-9";

        seedSnapshot(
          PageSnapshots.key("history-url-restored-9", "/restored?tab=2"),
          "/restored?tab=2",
        );

        moveTo("/restored?tab=1", "history-url-restored-9");
        await BackForward.handlePopstateEvent({
          state: "history-url-restored-9",
        });

        sinon.assert.calledOnce(reloadStub);
        assert.equal(App.instanceId, instanceId);
      });

      // Two URLs can have the same hash.
      it("finds nothing under the entry's key when the snapshot is of another URL", async () => {
        BackForward.historyId = "history-url-10";

        seedSnapshot(
          PageSnapshots.key("history-url-restored-10", "/restored?tab=1"),
          "/restored?tab=2",
        );

        moveTo("/restored?tab=1", "history-url-restored-10");
        await BackForward.handlePopstateEvent({
          state: "history-url-restored-10",
        });

        sinon.assert.calledOnce(reloadStub);
        assert.equal(App.instanceId, instanceId);
      });

      // A filter the page being left debounces, say. It changes the URL of the entry the browser is
      // on.
      it("reloads the entry when app code changes its URL before its snapshot is restored", async () => {
        BackForward.historyId = "history-url-11";

        seedSnapshot(
          PageSnapshots.key("history-url-restored-11", "/restored?tab=1"),
          "/restored?tab=1",
        );

        moveTo("/restored?tab=1", "history-url-restored-11");

        const restoring = BackForward.handlePopstateEvent({
          state: "history-url-restored-11",
        });

        moveTo("/restored?tab=2", "history-url-restored-11");
        await restoring;
        await waitForEventLoop();

        sinon.assert.calledOnce(reloadStub);
        assert.equal(App.instanceId, instanceId);
        assert.equal(BackForward.pageUrl, "/left?tab=1");
      });

      it("reloads the entry when app code changes its URL before the server is asked for its page", async () => {
        const fetchPageStub = sinon.stub(Client, "fetchPage");
        const originalLiveReload = globalThis.Hologram.config.liveReload;

        // Where live reload runs, the server is asked whether the snapshot is outdated.
        fetchPageDigestStub.callsFake(async () => {
          moveTo("/restored?tab=2", "history-url-restored-13");
          return "restored-under-url-2";
        });

        globalThis.Hologram.config.liveReload = true;
        BackForward.historyId = "history-url-13";
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};

        seedSnapshot(
          PageSnapshots.key("history-url-restored-13", "/restored?tab=1"),
          "/restored?tab=1",
        );

        moveTo("/restored?tab=1", "history-url-restored-13");

        try {
          await BackForward.handlePopstateEvent({
            state: "history-url-restored-13",
          });

          await waitForEventLoop();

          sinon.assert.calledOnce(fetchPageDigestStub);
          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(fetchPageStub);
        } finally {
          fetchPageStub.restore();
          globalThis.Hologram.config.liveReload = originalLiveReload;
          PageRender.virtualDocument = null;
        }
      });

      // A popstate listener of the app's that runs before Hologram's, or an unload before popstate.
      it("is the page's while the popstate of a Back or Forward is still to come", () => {
        BackForward.historyId = "history-url-12";
        BackForward.isPopstateComing = true;
        moveTo("/destination", "history-url-elsewhere-12");

        Hologram.handleBeforeunloadEvent();

        assert.equal(
          savedSnapshot("history-url-12", "/left?tab=1").url,
          "/left?tab=1",
        );

        assert.equal(savedCount(), 1);
      });

      describe("a navigation that takes over from a popstate", () => {
        const payload = {
          chunks: [],
          identityPeriod: null,
          pageDigest: "taking-over",
          pageModule: Serializer.serialize(
            Type.alias("Hologram.Test.Fixtures.TakingOver"),
            "client",
          ),
          type: "page",
        };

        let frames;

        beforeEach(() => {
          frames = [];
          window.requestAnimationFrame = (callback) => frames.push(callback);
        });

        afterEach(() => {
          delete window.requestAnimationFrame;
        });

        it("saves the page under its own URL", async () => {
          BackForward.historyId = "history-url-13";
          moveTo("/left?tab=2", "history-url-elsewhere-13");

          const deciding = BackForward.handlePopstateEvent({
            state: "history-url-elsewhere-13",
          });

          const setItemSpy = sinon.spy(
            Object.getPrototypeOf(sessionStorage),
            "setItem",
          );

          try {
            await Navigation.loadNewPage("/clicked", payload);
            await deciding;

            // The popstate's save and the navigation's.
            const key = PageSnapshots.key("history-url-13", "/left?tab=1");

            assert.deepStrictEqual(
              setItemSpy.args.map(([savedKey]) => savedKey),
              [key, key],
            );
          } finally {
            setItemSpy.restore();
          }
        });

        // The entry is made on top of the one the browser went to, whose page never came.
        it("reloads an entry made for a #fragment meanwhile", async () => {
          BackForward.historyId = "history-url-14";
          moveTo("/left?tab=2", "history-url-elsewhere-14");

          const deciding = BackForward.handlePopstateEvent({
            state: "history-url-elsewhere-14",
          });

          await Navigation.loadNewPage("/clicked", payload);
          await deciding;

          sinon.assert.notCalled(reloadStub);

          moveTo("/left?tab=2#section");
          await BackForward.handlePopstateEvent({state: null});

          sinon.assert.calledOnce(reloadStub);
          assert.isNull(history.state);
          assert.equal(BackForward.pageUrl, "/left?tab=1");
        });
      });

      // A filter the page being left debounces, say.
      it("is the address bar's when app code changes it after the page is saved for a navigation", async () => {
        BackForward.historyId = "history-url-15";

        const frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        // What the frame does after the save is not reached.
        const scrollToStub = sinon
          .stub(window, "scrollTo")
          .throws(new Error("not to be shown"));

        try {
          await Navigation.loadNewPage("/clicked", {
            chunks: [],
            identityPeriod: null,
            pageDigest: "clicked",
            pageModule: Serializer.serialize(
              Type.alias("Hologram.Test.Fixtures.Clicked"),
              "client",
            ),
            type: "page",
          });

          moveTo("/left?filter=x");
          assert.throws(() => frames[0](), "not to be shown");
        } finally {
          scrollToStub.restore();
          delete window.requestAnimationFrame;
        }

        await waitForEventLoop();

        assert.equal(
          savedSnapshot("history-url-15", "/left?filter=x").url,
          "/left?filter=x",
        );
      });
    });

    // The first render matches the page's own render against the page the server sent, so Back or
    // Forward before it waits for it, and then carries on as on a running page, or reloads the
    // entry when the start failed.
    describe("before the first render", () => {
      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredBeforeFirstRender",
      );

      const pageRender = {sel: "html", data: {}, children: []};

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      // Filed under a history id of its own each time, since the handler keeps what it reads.
      const seedSnapshot = (historyId, identityPeriod) => {
        const pageSnapshot = {
          chunkDigests: [],
          componentRegistryEntries: Type.map(),
          identityPeriod: identityPeriod,
          instanceId: "restored-instance",
          instanceToken: "restored-instance-token",
          pageDigest: "restored-before-first-render-1",
          pageModule: pageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // The page's first render, with the page's render, the mirror and the patch stubbed.
      const firstRender = () => {
        sinon.stub(Renderer, "renderPage").returns(pageRender);
        sinon.stub(EventListenerRegistry, "reconcile");
        sinon.stub(EventListeners, "recheckScrollEdges");
        sinon.stub(LiveReload, "removePhoenixReloader");
        sinon.stub(Vdom, "patchVirtualDocument").returns(pageRender);

        const mirrorStub = sinon.stub(Vdom, "mirror").returns(pageRender);

        PageRender.render();

        return mirrorStub;
      };

      let fetchPageDigestStub,
        fetchPageStub,
        instanceId,
        instanceToken,
        originalHistoryId,
        reloadStub;

      beforeEach(() => {
        BootState.state = "pending";
        PageRender.virtualDocument = null;
        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        originalHistoryId = BackForward.historyId;
        sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");
        reloadStub = sinon.stub(BrowserLocation, "reload");

        // The page's bundle is in, so the snapshot is restored, and the mount is left out.
        ScriptRegistry.statuses.set("restored-before-first-render-1", "loaded");
        sinon.stub(PageMount, "mountWhenReady");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-before-first-render-1");
            }

            return Promise.resolve("restored-before-first-render-1");
          });
      });

      afterEach(() => {
        sinon.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);
        PageRender.virtualDocument = null;

        sessionStorage.clear();
        ComponentRegistry.clear();
        ElementRefRegistry.clear();
        Renderer.listenerBindings = [];
        Renderer.resetFocusCandidates();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        BackForward.historyId = originalHistoryId;
        PageEpochs.deadEpochs.clear();
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      it("waits for the first render, which mirrors the page's own render, and then restores the entry's snapshot", async () => {
        seedSnapshot("history-before-first-render-1", IdentityTracker.period);
        const navigationCount = Navigation.count;

        const popstate = BackForward.handlePopstateEvent({
          state: "history-before-first-render-1",
        });

        await flushPromises();

        assert.equal(Navigation.count, navigationCount);
        sinon.assert.notCalled(fetchPageDigestStub);

        const mirrorStub = firstRender();

        // The first render mirrored the page with the snapshot not restored yet.
        sinon.assert.calledOnce(mirrorStub);
        assert.equal(App.instanceId, instanceId);

        await popstate;
        await flushPromises();

        sinon.assert.calledOnce(fetchPageDigestStub);
        assert.equal(App.instanceId, "restored-instance");
        assert.equal(App.instanceToken, "restored-instance-token");
      });

      // Without the wait the entry's page would be put on screen by a patch from no previous
      // render.
      it("asks for the entry's page after the first render when the snapshot can't be restored", async () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("tag-2");
        seedSnapshot("history-before-first-render-2", endedPeriod);

        const popstate = BackForward.handlePopstateEvent({
          state: "history-before-first-render-2",
        });

        await flushPromises();

        sinon.assert.notCalled(fetchPageStub);

        firstRender();

        await popstate;
        await flushPromises();

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      // The snapshot would be put on screen for an entry app code made another page's.
      it("reads the entry's id as it is after the first render when app code replaced the entry while it waited", async () => {
        seedSnapshot("history-before-first-render-5", IdentityTracker.period);

        const popstate = BackForward.handlePopstateEvent({
          state: "history-before-first-render-5",
        });

        await flushPromises();

        history.replaceState("history-replaced-entry", null);

        try {
          firstRender();

          await popstate;
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(fetchPageDigestStub);
          assert.equal(App.instanceId, instanceId);
        } finally {
          history.replaceState(null, null);
        }
      });

      it("reloads the entry at once when the start failed", async () => {
        BootState.state = "failed";
        seedSnapshot("history-before-first-render-3", IdentityTracker.period);
        const navigationCount = Navigation.count;

        await BackForward.handlePopstateEvent({
          state: "history-before-first-render-3",
        });

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageDigestStub);
        assert.equal(Navigation.count, navigationCount + 1);
      });

      it("takes over from a page still on its way when the start failed while the page is mounting", async () => {
        BootState.state = "failed";
        PageMount.isMounting = true;
        const navigationCount = Navigation.count;

        try {
          await BackForward.handlePopstateEvent({
            state: "history-before-first-render-7",
          });
        } finally {
          PageMount.isMounting = false;
        }

        assert.equal(Navigation.count, navigationCount + 1);
      });

      // A link clicked before Back, whose page would be put on screen under the entry gone back to.
      it("shows nothing of a page still on its way when the start failed", async () => {
        BootState.state = "failed";

        const loadNewPageStub = sinon.stub(Navigation, "loadNewPage");
        sinon.stub(Navigation, "pagePath").returns("/clicked");

        await Navigation.goTo(Type.alias("Hologram.Test.Fixtures.Clicked"));
        const [showPage] = fetchPageStub.firstCall.args;

        await BackForward.handlePopstateEvent({
          state: "history-before-first-render-6",
        });

        showPage({type: "page"});

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(loadNewPageStub);
      });

      // Without the note the reload would be checked again, and a script's push taken for a press
      // would load the page over and over.
      it("reloads the entry with a note that the reload is no move when the start failed and the press was found by address", async () => {
        BootState.state = "failed";

        const replaceLocationStub = sinon.stub(BrowserLocation, "replace");

        try {
          await BackForward.handlePopstateEvent({
            isFoundByAddress: true,
            state: "history-before-first-render-3",
          });

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(replaceLocationStub);

          assert.equal(
            sessionStorage.getItem("hologram_reload_note"),
            window.location.href,
          );
        } finally {
          replaceLocationStub.restore();
          sessionStorage.removeItem("hologram_reload_note");
        }
      });

      it("reloads the entry when the first render fails while it waits", async () => {
        seedSnapshot("history-before-first-render-4", IdentityTracker.period);

        const popstate = BackForward.handlePopstateEvent({
          state: "history-before-first-render-4",
        });

        await flushPromises();

        sinon.assert.notCalled(reloadStub);

        sinon.stub(Renderer, "renderPage").throws(new Error("my render error"));

        assert.throws(() => PageRender.render(), "my render error");

        await popstate;

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.notCalled(fetchPageDigestStub);
      });
    });

    describe("snapshots in OPFS", () => {
      let consoleErrorStub,
        fetchPageStub,
        fetchStub,
        instanceId,
        instanceToken,
        originalHistoryId,
        pageModuleStub,
        reloadStub;

      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredFromStorage",
      );

      const snapshotOf = (
        snapshotInstanceId,
        snapshotPageModule = pageModule,
      ) =>
        Serializer.serialize(
          {
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: snapshotInstanceId,
            instanceToken: `${snapshotInstanceId}-token`,
            pageDigest: "restored-1",
            pageModule: snapshotPageModule,
            pageParams: Type.map(),
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
            url: ownUrl(),
          },
          "client",
        );

      beforeEach(() => {
        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        originalHistoryId = BackForward.historyId;

        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");
        reloadStub = sinon.stub(BrowserLocation, "reload");

        // A page is on screen, so leaving it saves it.
        pageModuleStub = sinon
          .stub(MountedPage, "module")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        // The tab does not hold the page's code, so the server is asked which bundle serves it.
        fetchStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-1");
            }

            return Promise.resolve("restored-1");
          });
      });

      afterEach(() => {
        delete navigator.storage;

        pageModuleStub.restore();
        reloadStub.restore();
        fetchStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        BackForward.historyId = originalHistoryId;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      // No page has mounted in a document that is still starting.
      it("leaves the stored ETS tables alone until they have been read", async () => {
        const saveStub = sinon.stub(EtsStorage, "save");
        EtsStorage.isRestored = false;

        try {
          Hologram.handleBeforeunloadEvent();
          sinon.assert.notCalled(saveStub);

          // The read is held open, so an unload during it would write over the stored tables.
          let failRead;

          Object.defineProperty(navigator, "storage", {
            configurable: true,
            value: {
              getDirectory: () =>
                new Promise((_resolve, reject) => (failRead = reject)),
            },
          });

          const restoring = EtsStorage.restore();
          await waitForEventLoop();

          Hologram.handleBeforeunloadEvent();
          sinon.assert.notCalled(saveStub);

          failRead(new Error("no OPFS"));
          await restoring;

          Hologram.handleBeforeunloadEvent();
          sinon.assert.calledOnce(saveStub);
        } finally {
          EtsStorage.isRestored = false;
          saveStub.restore();
        }
      });

      it("saves nothing on beforeunload before a page has mounted", () => {
        installOpfs();
        BackForward.historyId = "history-opfs-11";
        pageModuleStub.returns(null);

        const snapshotKey = snapshotKeyOf("history-opfs-11");
        const storedSnapshot = snapshotOf("stored-instance");

        sessionStorage.setItem(snapshotKey, storedSnapshot);

        Hologram.handleBeforeunloadEvent();

        assert.strictEqual(sessionStorage.getItem(snapshotKey), storedSnapshot);
      });

      describe("moved there from session storage", () => {
        it("start once, with the document's first mount", async () => {
          const opfs = installOpfs();

          const mountedModule = Type.atom(
            "Elixir.Hologram.Test.Fixtures.MountedBeforeMove",
          );

          const assetPathEntries = AssetPathRegistry.entries;
          const moveSpy = sinon.spy(PageSnapshots, "moveSessionCopies");
          const renderStub = sinon.stub(PageRender, "render");
          const scrollToStub = sinon.stub(window, "scrollTo");
          const sseStartStub = sinon.stub(Sse, "start");

          BackForward.isSessionSnapshotMoveStarted = false;
          window.requestAnimationFrame = (callback) => callback();
          globalThis.Hologram.assetManifest = {};
          Hologram.dataLayer = null;

          opfs.files.set(
            snapshotKeyOf("history-move-14"),
            snapshotOf("instance-14", mountedModule),
          );

          opfs.files.set(
            snapshotKeyOf("history-move-15"),
            snapshotOf("instance-15", mountedModule),
          );

          try {
            await BackForward.handlePopstateEvent({state: "history-move-14"});
            await waitForEventLoop();
            sinon.assert.notCalled(moveSpy);
            sinon.assert.calledOnce(fetchStub);

            // The mounts below read the module of the page they mount.
            pageModuleStub.callThrough();

            globalThis.Hologram.pendingScripts = [
              {define: () => null, digest: "restored-1"},
            ];

            ScriptRegistry.defineLoaded({});
            await waitForEventLoop();

            sinon.assert.calledOnce(renderStub);
            sinon.assert.calledOnce(moveSpy);

            // The first mount registered the page's module, so this one mounts at once.
            await BackForward.handlePopstateEvent({state: "history-move-15"});
            await waitForEventLoop();

            sinon.assert.calledTwice(renderStub);
            sinon.assert.calledOnce(moveSpy);
            sinon.assert.calledOnce(fetchStub);
          } finally {
            delete window.requestAnimationFrame;
            delete globalThis.Hologram.assetManifest;
            AssetPathRegistry.entries = assetPathEntries;
            LiveReload.pageBundleDigests.delete(mountedModule.value);
            PageMount.isMounting = false;
            PageTransition.isPageShown = false;
            moveSpy.restore();
            renderStub.restore();
            scrollToStub.restore();
            sseStartStub.restore();
          }
        });
      });
    });

    // App code can push entries of its own with no state, which come with no id too.
    describe("entry app code pushed with no state", () => {
      let consoleErrorStub,
        originalHistoryId,
        originalPagePath,
        replaceStateStub,
        serializeSpy;

      beforeEach(() => {
        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-app-page";

        originalPagePath = BackForward.pagePath;
        BackForward.pagePath = window.location.pathname;

        consoleErrorStub = sinon.stub(console, "error");
        replaceStateStub = sinon.stub(history, "replaceState");

        // A page that is left is saved first, so a save means the handler left the page.
        serializeSpy = sinon.spy(Serializer, "serialize");
      });

      afterEach(() => {
        serializeSpy.restore();
        replaceStateStub.restore();
        consoleErrorStub.restore();

        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      // For a query string of the page's own, a tab or a filter, with Back and Forward to it
      // handled by the app.
      it("takes the id of the page on screen when it is under the page's path, whatever its query string", async () => {
        const originalState = history.state;
        const originalUrl = window.location.href;
        // Replaced rather than pushed, so no entry is left behind for later tests. The handler is
        // called directly, so it only needs the browser on such an entry.
        replaceStateStub.wrappedMethod.call(
          history,
          null,
          "",
          `${window.location.pathname}?tab=reviews`,
        );

        try {
          await BackForward.handlePopstateEvent({state: null});

          sinon.assert.calledOnceWithExactly(
            replaceStateStub,
            "history-app-page",
            null,
          );

          sinon.assert.notCalled(serializeSpy);
        } finally {
          replaceStateStub.wrappedMethod.call(
            history,
            originalState,
            "",
            originalUrl,
          );
        }
      });

      // Pushed while another page was on screen. Nothing was saved for it, and taking it for the
      // page on screen would leave that page under its URL.
      it("is reloaded when it is under another page's path", async () => {
        const reloadStub = sinon.stub(BrowserLocation, "reload");
        BackForward.pagePath = "/cart";

        try {
          await BackForward.handlePopstateEvent({state: null});

          sinon.assert.notCalled(replaceStateStub);
          sinon.assert.calledOnce(reloadStub);
        } finally {
          reloadStub.restore();
          sessionStorage.clear();
        }
      });
    });

    describe("snapshot of an error page", () => {
      const errorPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredErrorPage",
      );

      const requestedPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RequestedPage",
      );

      const errorPageParams = Type.map([
        [Type.atom("status"), Type.integer(403)],
      ]);

      const requestedPageParams = Type.map([
        [Type.atom("id"), Type.integer(7)],
      ]);

      const requestedPage = {
        pageModule: requestedPageModule,
        pageParams: requestedPageParams,
      };

      // Filed under a history id of its own each time, since the handler keeps what it reads.
      const seedSnapshot = (historyId, fields) => {
        const pageSnapshot = {
          chunkDigests: [],
          componentRegistryEntries: Type.map(),
          instanceId: "restored-instance",
          instanceToken: "restored-instance-token",
          pageDigest: "restored-error-page-1",
          pageModule: errorPageModule,
          pageParams: errorPageParams,
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
          ...fields,
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      const goTo = async (historyId) => {
        await BackForward.handlePopstateEvent({state: historyId});
        await waitForEventLoop();
      };

      let consoleErrorStub,
        fetchPageDigestStub,
        fetchPageStub,
        instanceId,
        instanceToken,
        mountWhenReadyStub,
        originalHistoryId;

      let resetCount = 0;

      beforeEach(() => {
        IdentityTracker.init("1.tag-1");

        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        originalHistoryId = BackForward.historyId;
        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        // The page's bundle is in, so the snapshot is restored, and the mount is left out.
        ScriptRegistry.statuses.set("restored-error-page-1", "loaded");
        mountWhenReadyStub = sinon.stub(PageMount, "mountWhenReady");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-error-page-1");
            }

            return Promise.resolve("restored-error-page-1");
          });
      });

      afterEach(async () => {
        // The tab shows a page that is not an error page again. Each time under another history
        // id, since a snapshot read once stays in memory, with the identity period it was read with.
        const resetHistoryId = `history-error-page-reset-${++resetCount}`;

        seedSnapshot(resetHistoryId, {
          identityPeriod: IdentityTracker.period,
          requestedPage: null,
        });

        await goTo(resetHistoryId);

        const requestedPageAfterReset = MountedPage.requestedPageModule();

        mountWhenReadyStub.restore();
        fetchPageDigestStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        clearIdentityTracker();

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(errorPageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        BackForward.historyId = originalHistoryId;
        PageUser.identityPeriod = null;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;

        assert.isNull(requestedPageAfterReset);
      });

      // The requested page's middleware runs again, so a visitor who logged in since gets the page.
      it("is passed over, and the requested page asked for, when the identity changed since it was taken", async () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        seedSnapshot("history-error-page-1", {
          identityPeriod: endedPeriod,
          requestedPage: requestedPage,
        });

        await goTo("history-error-page-1");

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      // The address bar keeps the URL the visitor asked for while the error page is shown.
      it("asks for the requested page with the path in the address bar", async () => {
        const originalUrl = window.location.href;
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        history.replaceState(history.state, "", "/requested/5?tab=files#top");

        try {
          seedSnapshot("history-error-page-10", {
            identityPeriod: endedPeriod,
            requestedPage: requestedPage,
          });

          await goTo("history-error-page-10");
        } finally {
          history.replaceState(history.state, "", originalUrl);
        }

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(
          fetchPageStub.firstCall.args[2].pagePath,
          "/requested/5?tab=files#top",
        );
      });

      // The snapshot doesn't hold which code of the requested page denied the request, which may
      // have changed since.
      it("is passed over, and the requested page asked for, where live reload runs", async () => {
        globalThis.Hologram.config.liveReload = true;

        seedSnapshot("history-error-page-9", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        try {
          await goTo("history-error-page-9");
        } finally {
          globalThis.Hologram.config.liveReload = false;
        }

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      it("is restored with no request for a page when it can be used", async () => {
        seedSnapshot("history-error-page-2", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        await goTo("history-error-page-2");

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.strictEqual(App.instanceToken, "restored-instance-token");
        assert.deepStrictEqual(MountedPage.module(), errorPageModule);

        assert.deepStrictEqual(
          MountedPage.requestedPageModule(),
          requestedPageModule,
        );

        sinon.assert.notCalled(fetchPageStub);
      });

      it("names the requested page again when the restored error page is left", async () => {
        seedSnapshot("history-error-page-3", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        seedSnapshot("history-error-page-4", {
          identityPeriod: IdentityTracker.period,
          requestedPage: null,
        });

        await goTo("history-error-page-3");

        // What is read below is what leaving the page saved.
        sessionStorage.removeItem(snapshotKeyOf("history-error-page-3"));

        await goTo("history-error-page-4");

        const savedSnapshot = Deserializer.deserialize(
          sessionStorage.getItem(snapshotKeyOf("history-error-page-3")),
        );

        assert.deepStrictEqual(savedSnapshot.requestedPage, requestedPage);
      });

      it("leaves no requested page behind when a page that is not an error page is restored after it", async () => {
        seedSnapshot("history-error-page-5", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        seedSnapshot("history-error-page-6", {
          identityPeriod: IdentityTracker.period,
          requestedPage: null,
        });

        await goTo("history-error-page-5");
        await goTo("history-error-page-6");

        assert.isNull(MountedPage.requestedPageModule());
      });

      it("leaves no requested page behind when a snapshot taken before snapshots saved it is restored after it", async () => {
        seedSnapshot("history-error-page-7", {
          identityPeriod: IdentityTracker.period,
          requestedPage: requestedPage,
        });

        seedSnapshot("history-error-page-8", {
          identityPeriod: IdentityTracker.period,
        });

        await goTo("history-error-page-7");
        await goTo("history-error-page-8");

        assert.isNull(MountedPage.requestedPageModule());
      });
    });

    // A snapshot taken for another identity can hold another user's state.
    describe("snapshot taken for another identity", () => {
      const pageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredForIdentity",
      );

      const flushPromises = () =>
        new Promise((resolve) => setTimeout(resolve, 0));

      // Filed under a history id of its own each time, since the handler keeps what it reads. A
      // snapshot with no period is one taken before snapshots were stamped.
      const seedSnapshot = (historyId, identityPeriodFields) => {
        const pageSnapshot = {
          chunkDigests: [],
          componentRegistryEntries: Type.map(),
          pageDigest: "restored-for-identity-1",
          ...identityPeriodFields,
          instanceId: "restored-instance",
          instanceToken: "restored-instance-token",
          pageModule: pageModule,
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
          url: ownUrl(),
        };

        sessionStorage.setItem(
          snapshotKeyOf(historyId),
          Serializer.serialize(pageSnapshot, "client"),
        );
      };

      // Leaves the period the tests seed a snapshot with behind, as a logout would.
      const endPeriod = () => {
        const endedPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        return endedPeriod;
      };

      let consoleErrorStub,
        fetchPageDigestStub,
        fetchPageStub,
        instanceId,
        instanceToken,
        mountWhenReadyStub,
        originalHistoryId;

      beforeEach(() => {
        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        originalHistoryId = BackForward.historyId;
        consoleErrorStub = sinon.stub(console, "error");
        fetchPageStub = sinon.stub(Client, "fetchPage");

        // The page's bundle is in, so the snapshot is restored, and the mount is left out.
        ScriptRegistry.statuses.set("restored-for-identity-1", "loaded");
        mountWhenReadyStub = sinon.stub(PageMount, "mountWhenReady");

        fetchPageDigestStub = sinon
          .stub(Client, "fetchPageDigest")
          .callsFake((_pageModule, onSuccess) => {
            if (onSuccess) {
              onSuccess("restored-for-identity-1");
            }

            return Promise.resolve("restored-for-identity-1");
          });
      });

      afterEach(() => {
        mountWhenReadyStub.restore();
        fetchPageDigestStub.restore();
        fetchPageStub.restore();
        consoleErrorStub.restore();
        globalThis.Hologram.config.liveReload = false;

        document.head
          .querySelectorAll("script[src^='/hologram/']")
          .forEach((script) => script.remove());

        ScriptRegistry.statuses.clear();
        MountGate.require([]);
        MountGate.cancel();
        LiveReload.pageBundleDigests.delete(pageModule.value);

        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        BackForward.historyId = originalHistoryId;
        PageEpochs.domEpoch = 0;
        PageEpochs.registryEpoch = 0;
      });

      describe("the answers it saved", () => {
        const lazyAnswers = [
          ["c1/App.Page/total", {count: 42, key: "{}"}],
          [
            "c1/App.Page/tasks",
            {key: '{"entity":"App.Task"}', rootIds: ["t1"], term: {limit: 5n}},
          ],
        ];

        let dataLayer, originalAssetManifest, originalChunksDigest;

        // A snapshot stamped with the build this document runs, but for the given fields.
        const restoreStamped = async (historyId, fields) => {
          seedSnapshot(historyId, {
            chunksDigest: "CHUNKS1",
            dataModelBundleDigest: "MODEL1",
            identityPeriod: "a-period-of-another-document",
            identityTag: "1.tag-1",
            lazyAnswers,
            pageDigest: "restored-for-identity-1",
            runtimeDigest: "RUNTIME1",
            ...fields,
          });

          globalThis.Hologram.assetManifest = {
            "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
            "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
          };

          globalThis.Hologram.chunksDigest = "CHUNKS1";

          await BackForward.handlePopstateEvent({state: historyId});
          await flushPromises();
        };

        beforeEach(() => {
          originalAssetManifest = globalThis.Hologram.assetManifest;
          originalChunksDigest = globalThis.Hologram.chunksDigest;

          dataLayer = {
            actorKeyChanges: () => 0,
            ingestMountData: sinon.spy(),
            pageAnswers: () => [],
            pageCounts: () => [],
            restoreAnswers: sinon.spy(),
            restoreCounts: sinon.spy(),
            saved: async () => null,
            stopped: () => false,
          };

          Hologram.dataLayer = dataLayer;
        });

        afterEach(() => {
          Hologram.dataLayer = null;
          globalThis.Hologram.assetManifest = originalAssetManifest;
          globalThis.Hologram.chunksDigest = originalChunksDigest;
        });

        it("go to the data layer when another document took it, in the build they were taken with", async () => {
          await restoreStamped("history-answers-1", {});

          sinon.assert.calledOnceWithExactly(
            dataLayer.restoreAnswers,
            lazyAnswers,
          );
        });

        it("go to the data layer when this document took it, in the build they were taken with", async () => {
          await restoreStamped("history-answers-2", {
            identityPeriod: IdentityTracker.period,
          });

          sinon.assert.calledOnceWithExactly(
            dataLayer.restoreAnswers,
            lazyAnswers,
          );
        });

        // Code of another build can read something else in the field, so the snapshot isn't
        // restored at all.
        for (const [digest, fields] of [
          ["page bundle", {pageDigest: "restored-for-identity-0"}],
          ["runtime", {runtimeDigest: "RUNTIME0"}],
          ["data model", {dataModelBundleDigest: "MODEL0"}],
          ["chunks digest", {chunksDigest: "CHUNKS0"}],
        ]) {
          it(`stay out of a build with another ${digest}`, async () => {
            await restoreStamped(`history-answers-${digest}`, fields);

            sinon.assert.notCalled(dataLayer.restoreAnswers);
          });
        }

        it("stay out when the identity changed since it was taken", async () => {
          seedSnapshot("history-answers-3", {
            identityPeriod: endPeriod(),
            lazyAnswers,
          });

          await BackForward.handlePopstateEvent({state: "history-answers-3"});
          await flushPromises();

          sinon.assert.notCalled(dataLayer.restoreAnswers);
        });
      });

      describe("the counts it saved", () => {
        const carriedCounts = [
          ["App.Page/total/", 42, ["App.Task"]],
          ["App.Page/other/", 7, null],
        ];

        let restoreCounts;

        beforeEach(() => {
          restoreCounts = sinon.spy();

          Hologram.dataLayer = {
            actorKeyChanges: () => 0,
            pageAnswers: () => [],
            pageCounts: () => [],
            restoreAnswers: () => {},
            restoreCounts,
            saved: async () => null,
            stopped: () => false,
          };
        });

        afterEach(() => {
          Hologram.dataLayer = null;
        });

        // A reloaded document keeps the entries the document before it pushed, and never held
        // the numbers of their pages.
        it("go to the data layer when another document took it", async () => {
          seedSnapshot("history-counts-1", {
            carriedCounts,
            identityPeriod: "a-period-of-another-document",
            identityTag: "1.tag-1",
          });

          await BackForward.handlePopstateEvent({state: "history-counts-1"});
          await flushPromises();

          sinon.assert.calledOnceWithExactly(restoreCounts, carriedCounts);
        });

        it("go to the data layer when this document took it", async () => {
          seedSnapshot("history-counts-2", {
            carriedCounts,
            identityPeriod: IdentityTracker.period,
          });

          await BackForward.handlePopstateEvent({state: "history-counts-2"});
          await flushPromises();

          sinon.assert.calledOnceWithExactly(restoreCounts, carriedCounts);
        });

        it("are none for a snapshot an earlier build took", async () => {
          seedSnapshot("history-counts-3", {
            identityPeriod: "a-period-of-another-document",
            identityTag: "1.tag-1",
          });

          await BackForward.handlePopstateEvent({state: "history-counts-3"});
          await flushPromises();

          sinon.assert.calledOnceWithExactly(restoreCounts, undefined);
        });
      });

      // The page is asked for the way a fresh visit asks for it, so its middleware runs. The
      // identity is asked about before the code, which where live reload runs is a round trip.
      it("is passed over, and the entry's page asked for, when the identity changed since it was taken", async () => {
        globalThis.Hologram.config.liveReload = true;
        seedSnapshot("history-identity-1", {identityPeriod: endPeriod()});

        await BackForward.handlePopstateEvent({state: "history-identity-1"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.notCalled(fetchPageDigestStub);
        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      // The fetch is a round trip, and a click on a link meanwhile takes over even before its own
      // page has arrived.
      it("leaves the entry's page off screen when the visitor began another navigation while it was fetched", async () => {
        seedSnapshot("history-identity-6", {identityPeriod: endPeriod()});

        await BackForward.handlePopstateEvent({state: "history-identity-6"});
        await flushPromises();

        // What a click on a link does (see PagePrefetch.load).
        Navigation.count += 1;

        const [showPage] = fetchPageStub.firstCall.args;
        const loadNewPageStub = sinon.stub(Navigation, "loadNewPage");

        try {
          showPage({type: "page"});

          sinon.assert.notCalled(loadNewPageStub);
        } finally {
          loadNewPageStub.restore();
        }
      });

      // A reloaded document keeps the history entries the document before it pushed, so popstate
      // reaches snapshots that document took, which name a period of its own.
      it("is restored when another document took it for the identity the tab is in", async () => {
        seedSnapshot("history-identity-7", {
          identityPeriod: "period-of-another-document",
          identityTag: IdentityTracker.tag,
        });

        await BackForward.handlePopstateEvent({state: "history-identity-7"});
        await flushPromises();

        assert.strictEqual(App.instanceId, "restored-instance");
        assert.strictEqual(App.instanceToken, "restored-instance-token");
        assert.equal(PageUser.identityPeriod, IdentityTracker.period);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is passed over when another document took it for another identity", async () => {
        seedSnapshot("history-identity-8", {
          identityPeriod: "period-of-another-document",
          identityTag: "tag-of-another-identity",
        });

        await BackForward.handlePopstateEvent({state: "history-identity-8"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // Its page was on screen when the identity changed under it, in the document that took it.
      it("is passed over when another document took it with no identity tag", async () => {
        seedSnapshot("history-identity-9", {
          identityPeriod: "period-of-another-document",
          identityTag: null,
        });

        await BackForward.handlePopstateEvent({state: "history-identity-9"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // The identity changed in this document and changed back, so a response that left before
      // the change can have put the old tag back: the tag is trusted no more.
      it("is passed over when another document took it and the identity changed here since", async () => {
        IdentityTracker.observe("2.tag-2");
        IdentityTracker.observe("1.tag-1");

        seedSnapshot("history-identity-10", {
          identityPeriod: "period-of-another-document",
          identityTag: "1.tag-1",
        });

        await BackForward.handlePopstateEvent({state: "history-identity-10"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // Its page can hold what the identity in between put in it.
      it("is passed over when this document took it before the identity changed and changed back", async () => {
        const takenInPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");
        IdentityTracker.observe("1.tag-1");

        seedSnapshot("history-identity-11", {
          identityPeriod: takenInPeriod,
          identityTag: "1.tag-1",
        });

        await BackForward.handlePopstateEvent({state: "history-identity-11"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      it("is passed over when it holds no identity period", async () => {
        seedSnapshot("history-identity-2", {});

        await BackForward.handlePopstateEvent({state: "history-identity-2"});
        await flushPromises();

        assert.strictEqual(App.instanceId, instanceId);
        sinon.assert.calledOnce(fetchPageStub);
      });

      it("is restored for the identity it was taken for, and the page takes its period", async () => {
        seedSnapshot("history-identity-3", {
          identityPeriod: IdentityTracker.period,
        });

        try {
          await BackForward.handlePopstateEvent({state: "history-identity-3"});
          await flushPromises();

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.strictEqual(App.instanceToken, "restored-instance-token");
          assert.equal(PageUser.identityPeriod, IdentityTracker.period);
          assert.equal(Sse.receiptsPeriod, IdentityTracker.period);
          sinon.assert.notCalled(fetchPageStub);
        } finally {
          Sse.receiptsPeriod = null;
        }
      });

      // Its commands carry the seal, which the server answers a refusal by the CSRF check by.
      it("acts for the user of the period it was restored for", async () => {
        const originalPageUserSeal = globalThis.Hologram.pageUserSeal;
        globalThis.Hologram.pageUserSeal = "seal-of-the-page-left";

        IdentityTracker.observeResponse({
          headers: new Headers({
            "hologram-identity-tag": "2.tag-2",
            "hologram-user-seal": "seal-2",
          }),
        });

        seedSnapshot("history-identity-12", {
          identityPeriod: IdentityTracker.period,
        });

        try {
          await BackForward.handlePopstateEvent({state: "history-identity-12"});
          await flushPromises();

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.strictEqual(App.instanceToken, "restored-instance-token");
          assert.equal(globalThis.Hologram.pageUserSeal, "seal-2");
        } finally {
          globalThis.Hologram.pageUserSeal = originalPageUserSeal;
          Sse.receiptsPeriod = null;
        }
      });

      // A period begun by a tag alone, say one another tab broadcast, names no user yet.
      it("acts for no known user when its period has no seal", async () => {
        const originalPageUserSeal = globalThis.Hologram.pageUserSeal;
        globalThis.Hologram.pageUserSeal = "seal-of-the-page-left";

        IdentityTracker.observe("2.tag-2");

        seedSnapshot("history-identity-13", {
          identityPeriod: IdentityTracker.period,
        });

        try {
          await BackForward.handlePopstateEvent({state: "history-identity-13"});
          await flushPromises();

          assert.strictEqual(App.instanceId, "restored-instance");
          assert.strictEqual(App.instanceToken, "restored-instance-token");
          assert.isNull(globalThis.Hologram.pageUserSeal);
        } finally {
          globalThis.Hologram.pageUserSeal = originalPageUserSeal;
          Sse.receiptsPeriod = null;
        }
      });

      // An entry with no id is taken for the page on screen only under its path.
      it("records the path the restored page is shown under", async () => {
        const originalPagePath = BackForward.pagePath;
        BackForward.pagePath = "/left-page";

        try {
          seedSnapshot("history-identity-5", {
            identityPeriod: IdentityTracker.period,
          });

          await BackForward.handlePopstateEvent({state: "history-identity-5"});
          await flushPromises();

          assert.equal(BackForward.pagePath, window.location.pathname);
        } finally {
          BackForward.pagePath = originalPagePath;
        }
      });

      // The address bar shows the entry's URL already, and a replace to it is only a jump within
      // the document when the URL has a fragment.
      it("reloads the entry when the server answers it with something other than a page", async () => {
        const reloadStub = sinon.stub(BrowserLocation, "reload");
        const replaceStub = sinon.stub(BrowserLocation, "replace");

        try {
          seedSnapshot("history-identity-4", {identityPeriod: endPeriod()});

          await BackForward.handlePopstateEvent({state: "history-identity-4"});
          await flushPromises();

          const [_onSuccess, onNotPage] = fetchPageStub.firstCall.args;
          onNotPage();
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
          sinon.assert.notCalled(replaceStub);
        } finally {
          reloadStub.restore();
          replaceStub.restore();
        }
      });

      it("waits for the store before reloading an entry the server answers with no page", async () => {
        const reloadStub = sinon.stub(BrowserLocation, "reload");
        let record;

        try {
          seedSnapshot("history-identity-5", {identityPeriod: endPeriod()});

          await BackForward.handlePopstateEvent({state: "history-identity-5"});
          await flushPromises();

          const [_onSuccess, onNotPage] = fetchPageStub.firstCall.args;

          Hologram.dataLayer = {
            saved: () =>
              new Promise((resolve) => {
                record = resolve;
              }),
            stopped: () => false,
          };

          onNotPage();
          await flushPromises();

          sinon.assert.notCalled(reloadStub);

          record();
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
        } finally {
          reloadStub.restore();
          Hologram.dataLayer = null;
        }
      });

      // The page being left runs no actions any more, so it can't stay on screen.
      describe("when the request for the entry's page fails", () => {
        const requestError = new Error("Failed to fetch");

        let epoch, originalVirtualDocument, reloadStub;

        // The popstate's handler rejects with the error, which is returned.
        const goToEntry = async (historyId) => {
          seedSnapshot(historyId, {identityPeriod: endPeriod()});

          let thrownError = null;

          try {
            await BackForward.handlePopstateEvent({state: historyId});
          } catch (error) {
            thrownError = error;
          }

          epoch = PageEpochs.registryEpoch;

          return thrownError;
        };

        beforeEach(() => {
          // A document with no page rendered is reloaded before anything is asked for.
          originalVirtualDocument = PageRender.virtualDocument;
          PageRender.virtualDocument = {};

          reloadStub = sinon.stub(BrowserLocation, "reload");
          fetchPageStub.rejects(requestError);
        });

        afterEach(() => {
          reloadStub.restore();
          Hologram.dataLayer = null;
          PageEpochs.deadEpochs.delete(epoch);
          PageRender.virtualDocument = originalVirtualDocument;
        });

        it("reloads the entry and still rejects with the error", async () => {
          const error = await goToEntry("history-identity-14");
          await flushPromises();

          assert.strictEqual(error, requestError);
          sinon.assert.calledOnce(fetchPageStub);
          sinon.assert.calledOnce(reloadStub);
          assert.isTrue(PageEpochs.deadEpochs.has(epoch));
        });

        it("waits for the store before reloading the entry", async () => {
          let record;

          const recorded = new Promise((resolve) => {
            record = resolve;
          });

          fetchPageStub.callsFake(() => {
            Hologram.dataLayer = {
              saved: () => recorded,
              stopped: () => false,
            };

            return Promise.reject(requestError);
          });

          await goToEntry("history-identity-15");
          await flushPromises();

          sinon.assert.notCalled(reloadStub);

          record();
          await flushPromises();

          sinon.assert.calledOnce(reloadStub);
        });

        it("changes nothing when a later navigation began meanwhile", async () => {
          fetchPageStub.callsFake(() => {
            Navigation.begin();

            return Promise.reject(requestError);
          });

          const error = await goToEntry("history-identity-16");
          await flushPromises();

          assert.strictEqual(error, requestError);
          sinon.assert.notCalled(reloadStub);
          assert.isFalse(PageEpochs.deadEpochs.has(epoch));
        });
      });
    });
  });

  describe("initHistoryId()", () => {
    let consoleErrorStub,
      fetchStub,
      getEntriesByTypeStub,
      originalHistoryId,
      reloadStub;

    beforeEach(() => {
      originalHistoryId = BackForward.historyId;

      // A reload of the entry, unless a test says otherwise.
      getEntriesByTypeStub = sinon.stub(performance, "getEntriesByType");
      stubNavigationType("reload");

      consoleErrorStub = sinon.stub(console, "error");
      fetchStub = sinon.stub(Client, "fetchPageDigest");
      reloadStub = sinon.stub(BrowserLocation, "reload");
      history.replaceState(null, null);
    });

    afterEach(() => {
      getEntriesByTypeStub.restore();
      reloadStub.restore();
      fetchStub.restore();
      consoleErrorStub.restore();
      sessionStorage.clear();
      delete globalThis.navigation;
      history.replaceState(null, null);
      BootState.state = "pending";
      BackForward.historyId = originalHistoryId;
      BackForward.untaggedEntries = new Map();
      PageEpochs.domEpoch = 0;
      PageEpochs.registryEpoch = 0;
    });

    // The browser is on the entry the document was loaded for, unless a test says otherwise.
    const documentEntry = (fields) => ({
      address: window.location.pathname,
      hasLeftEntry: false,
      isMoveHandled: false,
      key: "key-init-document",
      pathname: window.location.pathname,
      state: null,
      ...fields,
    });

    // As an earlier document that started on another entry listed it.
    const listEntry = (pageId, address = window.location.pathname) => {
      sessionStorage.setItem(
        "hologram_untagged_entries",
        JSON.stringify({
          "key-init-document": {address: address, pageId: pageId},
        }),
      );

      BackForward.loadUntaggedEntries();
    };

    const storedList = () =>
      JSON.parse(sessionStorage.getItem("hologram_untagged_entries"));

    const stubCurrentEntry = (key) => {
      globalThis.navigation = {currentEntry: {key: key}};
    };

    const stubNavigationType = (type) =>
      getEntriesByTypeStub.withArgs("navigation").returns([{type}]);

    it("takes the id of the entry the document was loaded for", () => {
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(
        documentEntry({state: "history-init-document-1"}),
      );

      assert.equal(BackForward.historyId, "history-init-document-1");
      assert.isNull(history.state);
    });

    it("tags the entry the document was loaded for with a new id when it has none", () => {
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(history.state, BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    // A script's push or a jump to a #fragment before the runtime started.
    it("tags the entry the browser went to with the id of the document's entry", () => {
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-document-2"}),
      );

      assert.equal(BackForward.historyId, "history-init-document-2");
      assert.equal(history.state, "history-init-document-2");
      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    it("gives the page a new id when the id of the document's entry isn't known, tags the entry the browser went to with it, and lists the document's entry", () => {
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

      const pageId = BackForward.historyId;
      const untaggedEntry = {address: window.location.pathname, pageId: pageId};

      assert.match(pageId, /^hologram-/);
      assert.equal(history.state, pageId);

      assert.deepStrictEqual(
        BackForward.untaggedEntries.get("key-init-document"),
        untaggedEntry,
      );

      assert.deepStrictEqual(storedList(), {
        "key-init-document": untaggedEntry,
      });
    });

    it("leaves an entry a script pushed with state of its own", () => {
      const scriptState = {scriptState: "init"};
      history.replaceState(scriptState, null);
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-document-3"}),
      );

      assert.deepStrictEqual(history.state, scriptState);
    });

    it("leaves the entry the browser went to when the move is handled as a Back or Forward", () => {
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, isMoveHandled: true}),
      );

      assert.isNull(history.state);
      assert.match(BackForward.historyId, /^hologram-/);

      assert.deepStrictEqual(
        BackForward.untaggedEntries.get("key-init-document"),
        {address: window.location.pathname, pageId: BackForward.historyId},
      );
    });

    it("gives the page no id when the id of the document's entry isn't known and the browser has no key for it", () => {
      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, isMoveHandled: true, key: null}),
      );

      assert.isNull(BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    // A reload of the entry, or a Back or Forward to it from a later document, which restores the
    // copy under the id (see BackForward.findDocumentSnapshot).
    it("takes the id an earlier document gave the page of a listed entry, tags the entry with it, and drops the entry from the list", () => {
      listEntry("history-init-page-1");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.equal(BackForward.historyId, "history-init-page-1");
      assert.equal(history.state, "history-init-page-1");
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    it("keeps a listed entry the browser left again before the runtime started, and tags the entry the browser went to with the entry's id", () => {
      listEntry("history-init-page-2");
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

      assert.equal(BackForward.historyId, "history-init-page-2");
      assert.equal(history.state, "history-init-page-2");

      assert.deepStrictEqual(storedList(), {
        "key-init-document": {
          pageId: "history-init-page-2",
          address: window.location.pathname,
        },
      });
    });

    it("takes the id an earlier document gave the page of a listed entry when the document was loaded by Back or Forward", () => {
      stubNavigationType("back_forward");
      listEntry("history-init-page-6");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.equal(BackForward.historyId, "history-init-page-6");
      assert.equal(history.state, "history-init-page-6");
      assert.isNull(storedList());
    });

    // A navigation that replaced the entry, as location.replace does, kept its key and its path for
    // another page, like the same path with another query string.
    it("drops a listed entry with the same path when a navigation replaced it with the document", () => {
      stubNavigationType("navigate");
      listEntry("history-init-page-7");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(history.state, BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // A reload the server redirected to another query string kept the entry's key and path for
    // another page.
    it("drops a listed entry whose query string is no longer the one it was listed with", () => {
      listEntry("history-init-page-8");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(
        documentEntry({address: `${window.location.pathname}?page=2`}),
      );

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // A navigation that replaced the entry, as location.replace does, kept its key for another
    // page.
    it("drops a listed entry whose path is no longer the one it was listed with", () => {
      listEntry("history-init-page-3", "/other-path");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(history.state, BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // The entry kept the id of the page the tab showed on it earlier, before a later document
    // listed it with a newer one.
    it("takes the listed id over an older id the entry carries, tags the entry with it, and drops the entry from the list", () => {
      history.replaceState("history-init-old-4", null);
      listEntry("history-init-page-4");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry({state: "history-init-old-4"}));

      assert.equal(BackForward.historyId, "history-init-page-4");
      assert.equal(history.state, "history-init-page-4");
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    it("takes the listed id over an older id the entry carries, and keeps the entry listed when the browser left it again before the runtime started", () => {
      listEntry("history-init-page-5");
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-old-5"}),
      );

      assert.equal(BackForward.historyId, "history-init-page-5");
      assert.equal(history.state, "history-init-page-5");

      assert.deepStrictEqual(storedList(), {
        "key-init-document": {
          pageId: "history-init-page-5",
          address: window.location.pathname,
        },
      });
    });

    describe("page on the entry the browser went to before the runtime started", () => {
      beforeEach(() => {
        BootState.state = "rendered";
      });

      const goBackAndForward = async (documentState) => {
        stubCurrentEntry("key-init-document");
        await BackForward.handlePopstateEvent({state: documentState});

        stubCurrentEntry("key-init-other");
        await BackForward.handlePopstateEvent({state: history.state});
      };

      // The visitor typed on the document's entry, which the browser went back to, then went
      // forward again. Neither move is to another page, so nothing is rendered over the typing.
      it("stays as it is on Back to the document's entry and Forward again, when the entry's id is known", async () => {
        stubCurrentEntry("key-init-other");

        BackForward.initHistoryId(
          documentEntry({hasLeftEntry: true, state: "history-init-document-4"}),
        );

        await goBackAndForward("history-init-document-4");

        assert.equal(BackForward.historyId, "history-init-document-4");
        assert.equal(PageEpochs.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("stays as it is on Back to the document's entry and Forward again, when the entry's id isn't known", async () => {
        stubCurrentEntry("key-init-other");

        BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

        const pageId = BackForward.historyId;

        await goBackAndForward(null);

        assert.equal(BackForward.historyId, pageId);
        assert.equal(BackForward.untaggedEntries.size, 0);
        assert.equal(PageEpochs.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      // The list is kept in memory too, which the return reads.
      it("stays as it is on Back to the document's entry and Forward again, where storage is denied", async () => {
        const setItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .throws(new Error("denied"));

        try {
          stubCurrentEntry("key-init-other");

          BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

          const pageId = BackForward.historyId;

          await goBackAndForward(null);

          assert.equal(BackForward.historyId, pageId);
          assert.equal(history.state, pageId);
          assert.equal(BackForward.untaggedEntries.size, 0);
          assert.equal(PageEpochs.registryEpoch, 0);
          sinon.assert.notCalled(fetchStub);
          sinon.assert.notCalled(reloadStub);
        } finally {
          setItemStub.restore();
        }
      });

      // The listed entry was reloaded, which renders the page afresh, and the browser then went
      // forward to the entry the earlier document's page ended up on, which has the same id.
      it("stays as it is on Forward after a reload of the listed entry", async () => {
        listEntry("history-init-page-6");
        stubCurrentEntry("key-init-document");

        BackForward.initHistoryId(documentEntry());

        stubCurrentEntry("key-init-other");
        await BackForward.handlePopstateEvent({state: "history-init-page-6"});

        assert.equal(BackForward.historyId, "history-init-page-6");
        assert.equal(PageEpochs.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });
    });
  });

  describe("isBackForwardLoad()", () => {
    let getEntriesByTypeStub;
    let originalNavigation;
    let originalPerformanceNavigation;

    const restoreOwnProperty = (object, key, original) => {
      if (original === undefined) {
        delete object[key];
      } else {
        Object.defineProperty(object, key, original);
      }
    };

    const stubNavigationType = (type) =>
      getEntriesByTypeStub.withArgs("navigation").returns([{type}]);

    beforeEach(() => {
      originalNavigation = Object.getOwnPropertyDescriptor(
        performance,
        "navigation",
      );

      originalPerformanceNavigation = Object.getOwnPropertyDescriptor(
        globalThis,
        "PerformanceNavigation",
      );

      getEntriesByTypeStub = sinon
        .stub(performance, "getEntriesByType")
        .returns([]);

      globalThis.PerformanceNavigation = {TYPE_BACK_FORWARD: 2};
    });

    afterEach(() => {
      getEntriesByTypeStub.restore();
      restoreOwnProperty(performance, "navigation", originalNavigation);

      restoreOwnProperty(
        globalThis,
        "PerformanceNavigation",
        originalPerformanceNavigation,
      );
    });

    it("is true for a document loaded by Back or Forward", () => {
      stubNavigationType("back_forward");
      assert.isTrue(BackForward.isBackForwardLoad());
    });

    // A link or location.assign() to the URL the tab already shows keeps the entry and its state.
    it("is false for a document loaded by a navigation", () => {
      stubNavigationType("navigate");
      assert.isFalse(BackForward.isBackForwardLoad());
    });

    it("is false for a reloaded document", () => {
      stubNavigationType("reload");
      assert.isFalse(BackForward.isBackForwardLoad());
    });

    it("goes by the navigation entry over the deprecated API", () => {
      stubNavigationType("navigate");
      performance.navigation = {type: 2};

      assert.isFalse(BackForward.isBackForwardLoad());
    });

    describe("with no navigation entry", () => {
      it("is true when the deprecated API records Back or Forward", () => {
        performance.navigation = {type: 2};
        assert.isTrue(BackForward.isBackForwardLoad());
      });

      it("is false when the deprecated API records another type", () => {
        performance.navigation = {type: 0};
        assert.isFalse(BackForward.isBackForwardLoad());
      });

      it("is false when nothing records it", () => {
        assert.isFalse(BackForward.isBackForwardLoad());
      });
    });
  });

  describe("isOnOtherPageEntry()", () => {
    let originalHistoryId;
    let originalState;

    beforeEach(() => {
      originalHistoryId = BackForward.historyId;
      originalState = history.state;

      BackForward.historyId = "hologram-a";
    });

    afterEach(() => {
      BackForward.historyId = originalHistoryId;
      history.replaceState(originalState, null);
    });

    it("is false on the entry of the page on screen", () => {
      history.replaceState("hologram-a", null);

      assert.isFalse(BackForward.isOnOtherPageEntry());
    });

    it("is true on the entry of another page", () => {
      history.replaceState("hologram-b", null);

      assert.isTrue(BackForward.isOnOtherPageEntry());
    });

    it("is false on an entry with no state", () => {
      history.replaceState(null, null);

      assert.isFalse(BackForward.isOnOtherPageEntry());
    });

    it("is false on an entry with a state of the app's", () => {
      history.replaceState({tab: 1}, null);

      assert.isFalse(BackForward.isOnOtherPageEntry());
    });
  });

  describe("listenForEntryChange()", () => {
    let listener;

    beforeEach(() => {
      globalThis.navigation = {
        addEventListener: sinon.spy((_eventName, callback) => {
          listener = callback;
        }),
      };

      BackForward.pageUrl = "/url-before-the-change";
    });

    afterEach(() => {
      delete globalThis.navigation;
    });

    it("listens for changes of the entry", () => {
      BackForward.listenForEntryChange();

      sinon.assert.calledOnceWithExactly(
        globalThis.navigation.addEventListener,
        "currententrychange",
        listener,
      );
    });

    it("takes the address bar's URL on a push", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "push"});

      assert.equal(BackForward.pageUrl, ownUrl());
    });

    it("takes the address bar's URL on a replace", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "replace"});

      assert.equal(BackForward.pageUrl, ownUrl());
    });

    // The page on screen is the one being left then.
    it("keeps the page's URL when the browser goes back or forward", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "traverse"});

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });

    it("keeps the page's URL on a replace while the browser is on another page's entry", () => {
      BackForward.isPageAtLocation = false;

      BackForward.listenForEntryChange();
      listener({navigationType: "replace"});

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });

    // A popstate listener of the app's that runs before Hologram's can change the entry's URL.
    it("keeps the page's URL on a replace between a Back or Forward and its popstate", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "traverse"});
      listener({navigationType: "replace"});

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });

    it("takes the address bar's URL again once the popstate has come", async () => {
      const originalHistoryId = BackForward.historyId;
      BootState.state = "rendered";
      BackForward.historyId = "history-entry-change";

      try {
        BackForward.listenForEntryChange();
        listener({navigationType: "traverse"});

        // The page stays, as the entry has its id.
        await BackForward.handlePopstateEvent({state: "history-entry-change"});

        BackForward.pageUrl = "/url-before-the-change";
        listener({navigationType: "replace"});

        assert.equal(BackForward.pageUrl, ownUrl());
      } finally {
        BootState.state = "pending";
        BackForward.historyId = originalHistoryId;
      }
    });

    it("does nothing in a browser without the Navigation API", () => {
      delete globalThis.navigation;

      BackForward.listenForEntryChange();

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });
  });

  describe("listenForPagehide()", () => {
    let addEventListenerStub;

    beforeEach(() => {
      addEventListenerStub = sinon.stub(window, "addEventListener");
      BackForward.untaggedEntriesMayBeStale = false;
    });

    afterEach(() => {
      addEventListenerStub.restore();
      BackForward.untaggedEntriesMayBeStale = false;
    });

    it("marks the list of untagged entries as maybe stale once the page is hidden", () => {
      BackForward.listenForPagehide();

      sinon.assert.calledOnceWithExactly(
        addEventListenerStub,
        "pagehide",
        sinon.match.func,
      );

      assert.isFalse(BackForward.untaggedEntriesMayBeStale);

      addEventListenerStub.firstCall.args[1]();

      assert.isTrue(BackForward.untaggedEntriesMayBeStale);
    });
  });

  describe("loadUntaggedEntries()", () => {
    afterEach(() => {
      sessionStorage.clear();
      BackForward.untaggedEntries = new Map();
    });

    it("reads the list from session storage", () => {
      sessionStorage.setItem(
        "hologram_untagged_entries",
        JSON.stringify({
          "key-load-1": {address: "/a", pageId: "history-load-1"},
        }),
      );

      BackForward.loadUntaggedEntries();

      assert.deepStrictEqual(
        BackForward.untaggedEntries,
        new Map([["key-load-1", {address: "/a", pageId: "history-load-1"}]]),
      );
    });

    it("holds none when nothing is stored", () => {
      BackForward.untaggedEntries = new Map([["key-load-2", {}]]);

      BackForward.loadUntaggedEntries();

      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    it("holds none where storage is denied", () => {
      const getItemStub = sinon
        .stub(Object.getPrototypeOf(sessionStorage), "getItem")
        .throws(new Error("denied"));

      try {
        BackForward.loadUntaggedEntries();
      } finally {
        getItemStub.restore();
      }

      assert.equal(BackForward.untaggedEntries.size, 0);
    });
  });

  // The browser records the reload as a plain one, whose document renders the page afresh.
  describe("reloadHistoryEntry() and wasReloadedForHistoryEntry()", () => {
    let originalState, originalUrl, reloadStub;

    beforeEach(() => {
      originalState = history.state;
      originalUrl = window.location.href;
      reloadStub = sinon.stub(BrowserLocation, "reload");
      sessionStorage.clear();
    });

    afterEach(() => {
      reloadStub.restore();
      history.replaceState(originalState, null, originalUrl);
      sessionStorage.clear();
    });

    it("tells the next document, once, that it was reloaded into this entry", () => {
      history.replaceState("entry-1", null);

      BackForward.reloadHistoryEntry();

      sinon.assert.calledOnce(reloadStub);
      assert.isTrue(BackForward.wasReloadedForHistoryEntry());
      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    it("doesn't count for another entry", () => {
      history.replaceState("entry-1", null);
      BackForward.reloadHistoryEntry();

      history.replaceState("entry-2", null);

      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    // App code can push entries of its own with the id of the page's.
    it("doesn't count under another URL", () => {
      history.replaceState("entry-1", null, "/page-1");
      BackForward.reloadHistoryEntry();

      history.replaceState("entry-1", null, "/page-2");

      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    it("doesn't count under another query string", () => {
      history.replaceState("entry-1", null, "/page?tab=1");
      BackForward.reloadHistoryEntry();

      history.replaceState("entry-1", null, "/page?tab=2");

      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    it("notes nothing for an entry with no id", () => {
      history.replaceState(null, null);

      BackForward.reloadHistoryEntry();

      sinon.assert.calledOnce(reloadStub);
      assert.isNull(sessionStorage.getItem("hologram_history_reload"));
    });

    it("still reloads when storage is refused", () => {
      history.replaceState("entry-1", null);

      const setItemStub = sinon
        .stub(window.Storage.prototype, "setItem")
        .throws(new Error("refused"));

      try {
        BackForward.reloadHistoryEntry();
      } finally {
        setItemStub.restore();
      }

      sinon.assert.calledOnce(reloadStub);
    });
  });

  describe("restoreDocumentSnapshot()", () => {
    const pageModule = Type.atom(
      "Elixir.Hologram.Test.Fixtures.RestoredIntoDocument",
    );

    const pageSnapshot = {
      chunkDigests: [],
      componentRegistryEntries: Type.map(),
      identityPeriod: null,
      instanceId: "restored-instance",
      instanceToken: "restored-instance-token",
      pageModule: pageModule,
      pageParams: Type.map(),
      scrollPosition: [0, 0],
      subscriptionReceipts: [],
    };

    const syncRows = {
      put_entity: {"App.User": [{id: "user-1", email: "user@example.com"}]},
    };

    // A read of a block holding none of them sets them to undefined.
    const bootFieldNames = [
      "assetManifest",
      "csrfToken",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
      "instanceToken",
      "replicaId",
      "replicaToken",
    ];

    let ingestMountDataSpy,
      instanceId,
      instanceToken,
      originalBootFields,
      originalSwitchNumber,
      restoreAnswersSpy,
      restoreCountsSpy;

    beforeEach(() => {
      instanceId = App.instanceId;
      instanceToken = App.instanceToken;
      originalSwitchNumber = Client.switchNumber;
      IdentityTracker.init("1.tag-1");

      originalBootFields = Object.fromEntries(
        bootFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      const block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      block.textContent = JSON.stringify({
        actorEntityId: "02x9QDX4pOzriCIlt0xKjn",
        actorKey: "02x9QDX4pOzriCIlt0xKjn",
        syncAnswers: {'{"entity":"App.User"}': ["user-1"]},
        syncCountTypes: {"App.Page/total/": ["App.Task"]},
        syncCounts: {"App.Page/total/": 3},
        syncInverses: {"App.Tag": {posts: ["App.Post", "tags"]}},
        syncLazyKeys: {'{"entity":"App.Task"}': []},
        syncLazyValues: {
          '{"entity":"App.Task"}': {"App.Task": {t1: {comment_count: 3}}},
        },
        syncLogSeq: "9007199254740995",
        syncPoint: "9007199254740993",
        syncPolicyDigest: "p0",
        syncRebuildSeq: 3,
        syncRows: syncRows,
        syncTokensDigest: "digest-1",
      });

      document.body.appendChild(block);
      BootData.read();

      ingestMountDataSpy = sinon.spy();
      restoreAnswersSpy = sinon.spy();
      restoreCountsSpy = sinon.spy();

      Hologram.dataLayer = {
        actorKeyChanges: () => 0,
        ingestMountData: ingestMountDataSpy,
        isStoreRestored: false,
        restoreAnswers: restoreAnswersSpy,
        restoreCounts: restoreCountsSpy,
      };
    });

    afterEach(() => {
      Hologram.dataLayer = null;

      document
        .querySelectorAll("#hologram-boot-data")
        .forEach((block) => block.remove());

      // With no block left, a read holds no boot data, so none leaks into a later test.
      BootData.read();

      for (const name of bootFieldNames) {
        globalThis.Hologram[name] = originalBootFields[name];
      }

      clearIdentityTracker();
      ComponentRegistry.clear();
      LiveReload.pageBundleDigests.delete(pageModule.value);
      App.instanceId = instanceId;
      App.instanceToken = instanceToken;
      Client.switchNumber = originalSwitchNumber;
      PageEpochs.domEpoch = 0;
      PageEpochs.registryEpoch = 0;
    });

    it("restores the snapshot's state", () => {
      BackForward.restoreDocumentSnapshot(pageSnapshot);

      assert.strictEqual(App.instanceId, "restored-instance");
      assert.strictEqual(App.instanceToken, "restored-instance-token");
      assert.strictEqual(PageEpochs.registryEpoch, 1);
    });

    // The mount after a restore reads no mount data, and a new document's database holds neither
    // who the document was rendered for, the rows its render read, nor the point it read them at
    // and the digest of the sync tokens it was read under.
    it("hands the data layer the document's own actor, rows and point", () => {
      BackForward.restoreDocumentSnapshot(pageSnapshot);

      sinon.assert.calledOnceWithExactly(ingestMountDataSpy, {
        actorEntityId: "02x9QDX4pOzriCIlt0xKjn",
        actorKey: "02x9QDX4pOzriCIlt0xKjn",
        identityPeriod: IdentityTracker.documentPeriod,
        syncAnswers: {'{"entity":"App.User"}': ["user-1"]},
        syncApplied: undefined,
        syncCountTypes: {"App.Page/total/": ["App.Task"]},
        syncCounts: {"App.Page/total/": 3},
        syncInverses: {"App.Tag": {posts: ["App.Post", "tags"]}},
        syncLazyKeys: {'{"entity":"App.Task"}': []},
        syncLazyValues: {
          '{"entity":"App.Task"}': {"App.Task": {t1: {comment_count: 3}}},
        },
        syncLogSeq: "9007199254740995",
        syncPoint: "9007199254740993",
        syncPolicyDigest: "p0",
        syncRebuildSeq: 3,
        syncRows: syncRows,
        syncTokensDigest: "digest-1",
      });
    });

    // The ingest lets go of the answers kept, so the snapshot's have to come after it.
    it("hands the data layer the answers the snapshot saved after them", () => {
      const lazyAnswers = [["c1/App.Page/total", {count: 3, key: "{}"}]];

      globalThis.Hologram.initialPageDigest = "PAGE1";

      BackForward.restoreDocumentSnapshot({
        ...pageSnapshot,
        lazyAnswers,
        pageDigest: "PAGE1",
        runtimeDigest: null,
      });

      sinon.assert.calledOnceWithExactly(restoreAnswersSpy, lazyAnswers);
      assert.isTrue(ingestMountDataSpy.calledBefore(restoreAnswersSpy));
    });

    it("hands the data layer no answers another build's page saved", () => {
      globalThis.Hologram.initialPageDigest = "PAGE1";

      BackForward.restoreDocumentSnapshot({
        ...pageSnapshot,
        lazyAnswers: [["c1/App.Page/total", {count: 3, key: "{}"}]],
        pageDigest: "PAGE0",
        runtimeDigest: null,
      });

      sinon.assert.calledOnceWithExactly(restoreAnswersSpy, []);
    });

    // The document has only the counts of the render the server has just made, which can have asked
    // for others than the restored state does. The ingest and the answers come first, as the ingest
    // lets go of the counts kept.
    it("hands the data layer the counts the snapshot saved after the document's own and the answers", () => {
      const carriedCounts = [["App.Page/other/", 7, ["App.Task"]]];

      BackForward.restoreDocumentSnapshot({...pageSnapshot, carriedCounts});

      sinon.assert.calledOnceWithExactly(restoreCountsSpy, carriedCounts);

      sinon.assert.callOrder(
        ingestMountDataSpy,
        restoreAnswersSpy,
        restoreCountsSpy,
      );
    });

    it("hands the data layer no counts for a snapshot an earlier build took", () => {
      BackForward.restoreDocumentSnapshot(pageSnapshot);

      sinon.assert.calledOnceWithExactly(restoreCountsSpy, undefined);
    });

    it("restores a page whose build has no data layer", () => {
      Hologram.dataLayer = null;

      assert.doesNotThrow(() =>
        BackForward.restoreDocumentSnapshot(pageSnapshot),
      );
    });

    // The clock went back since the document that saved the snapshot.
    it("numbers subscription switches on from the snapshot's number when it is higher", () => {
      Client.switchNumber = 1_000;

      BackForward.restoreDocumentSnapshot({
        ...pageSnapshot,
        switchNumber: 2_000,
      });

      assert.equal(Client.switchNumber, 2_000);
    });

    it("keeps the document's own switch number when it is higher than the snapshot's", () => {
      Client.switchNumber = 2_000;

      BackForward.restoreDocumentSnapshot({
        ...pageSnapshot,
        switchNumber: 1_000,
      });

      assert.equal(Client.switchNumber, 2_000);
    });

    it("keeps the document's own switch number for a snapshot taken before snapshots saved it", () => {
      Client.switchNumber = 2_000;

      BackForward.restoreDocumentSnapshot(pageSnapshot);

      assert.equal(Client.switchNumber, 2_000);
    });
  });

  describe("restoreStartSnapshot()", () => {
    const digest = "DOCUMENTCHUNK";
    const errorPageModule = Type.atom("Elixir.MyApp.ErrorPage1");
    const pageModule = Type.atom("Elixir.MyApp.Page1");

    const errorPageParams = (status) =>
      Type.map([[Type.atom("status"), Type.integer(status)]]);

    const requestedPage = {pageModule: pageModule, pageParams: Type.map()};

    const snapshot = (fields = {}) => ({
      chunkDigests: [],
      identityTag: "1.tag-1",
      pageDigest: "page-1",
      pageModule: pageModule,
      pageParams: Type.map(),
      requestedPage: null,
      runtimeDigest: null,
      url: ownUrl(),
      ...fields,
    });

    const errorPageSnapshot = (status) =>
      snapshot({
        pageModule: errorPageModule,
        pageParams: errorPageParams(status),
        requestedPage: requestedPage,
      });

    let originalFields, requestChunksStub, restoreStub;

    const loadErrorPageDocument = (status, requestedPageModule = pageModule) =>
      loadDocument({
        ...serializedPage(errorPageModule, errorPageParams(status)),
        requestedPage: serializedPage(requestedPageModule, Type.map()),
      });

    const assertPassedOver = async (pageSnapshot) => {
      await BackForward.restoreStartSnapshot(pageSnapshot);

      sinon.assert.notCalled(restoreStub);
    };

    const assertRestored = async (pageSnapshot) => {
      await BackForward.restoreStartSnapshot(pageSnapshot);

      sinon.assert.calledOnceWithExactly(restoreStub, pageSnapshot);
    };

    beforeEach(() => {
      requestChunksStub = sinon.stub(PageCode, "requestChunks");
      restoreStub = sinon.stub(BackForward, "restoreDocumentSnapshot");

      IdentityTracker.init("1.tag-1");

      originalFields = Object.fromEntries(
        documentFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      loadDocument(serializedPage(pageModule, Type.map()));

      // The document's own page bundle is in.
      ScriptRegistry.statuses.set("page-1", "loaded");
    });

    afterEach(() => {
      restoreStub.restore();
      requestChunksStub.restore();

      ScriptRegistry.statuses.clear();
      MountGate.require([]);
      MountGate.cancel();
      sessionStorage.clear();

      clearIdentityTracker();
      globalThis.Hologram.config.liveReload = false;

      // With no block left, a read holds no boot data, so none leaks into a later test.
      removeBlock();
      BootData.read();

      for (const name of documentFieldNames) {
        globalThis.Hologram[name] = originalFields[name];
      }
    });

    it("restores nothing when there is no snapshot", async () => {
      await BackForward.restoreStartSnapshot(null);

      sinon.assert.notCalled(restoreStub);
    });

    it("restores a snapshot taken for the identity the document was rendered for", async () => {
      await assertRestored(snapshot());
    });

    it("passes over a snapshot when a Back or Forward gave the document's page up while the chunks loaded", async () => {
      ScriptRegistry.statuses.set("late-chunk", "requested");

      try {
        const restoring = BackForward.restoreStartSnapshot(
          snapshot({chunkDigests: ["late-chunk"]}),
        );

        PageEpochs.markDead(PageEpochs.latest());

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "late-chunk"},
        ];
        ScriptRegistry.defineLoaded({});

        await restoring;

        sinon.assert.notCalled(restoreStub);
      } finally {
        PageEpochs.deadEpochs.clear();
      }
    });

    it("passes over a snapshot taken for another identity", async () => {
      await assertPassedOver(snapshot({identityTag: "2.tag-2"}));
    });

    // Taken before snapshots were tagged, or after the identity changed under its page.
    it("passes over a snapshot with no identity tag", async () => {
      const untagged = snapshot();
      delete untagged.identityTag;

      await assertPassedOver(snapshot({identityTag: null}));
      await assertPassedOver(untagged);
    });

    // A deploy can change any of them, and live reload doesn't run in production.
    describe("the code it was taken with", () => {
      const stamps = {
        chunksDigest: "CHUNKS1",
        dataModelBundleDigest: "MODEL1",
        pageDigest: "page-1",
        runtimeDigest: "RUNTIME1",
      };

      beforeEach(() => {
        loadDocument({
          ...serializedPage(pageModule, Type.map()),
          assetManifest: {
            "hologram/data-model.js": "/hologram/data-model-MODEL1.js",
            "hologram/runtime.js": "/hologram/runtime-RUNTIME1.js",
          },
          chunksDigest: "CHUNKS1",
        });
      });

      it("restores a snapshot taken with the document's code", async () => {
        await assertRestored(snapshot(stamps));
      });

      it("passes over a snapshot with no stamps", async () => {
        const unstamped = snapshot();
        delete unstamped.pageDigest;
        delete unstamped.runtimeDigest;

        await assertPassedOver(unstamped);
      });
    });

    it("restores a snapshot taken before snapshots saved the requested page", async () => {
      const oldSnapshot = snapshot();
      delete oldSnapshot.requestedPage;

      await assertRestored(oldSnapshot);
    });

    it("restores an error page's snapshot into a document with that error page", async () => {
      loadErrorPageDocument(404);

      await assertRestored(errorPageSnapshot(404));
    });

    it("passes over a page's snapshot when the document holds an error page in its place", async () => {
      loadErrorPageDocument(404);

      await assertPassedOver(snapshot());
    });

    it("passes over an error page's snapshot when the document holds the requested page", async () => {
      await assertPassedOver(errorPageSnapshot(404));
    });

    // An error page for several statuses can show something else for each.
    it("passes over an error page's snapshot when the document has that error page under another status", async () => {
      loadErrorPageDocument(403);

      await assertPassedOver(errorPageSnapshot(404));
    });

    it("passes over an error page's snapshot when the document has that error page in place of another page", async () => {
      loadErrorPageDocument(404, Type.atom("Elixir.MyApp.Page2"));

      await assertPassedOver(errorPageSnapshot(404));
    });

    // A page with a route that has become an error page since, or the other way around.
    it("passes over a snapshot of the document's page when only one of the two is of an error page", async () => {
      const routedPageSnapshot = snapshot({
        pageModule: errorPageModule,
        pageParams: errorPageParams(404),
      });

      loadErrorPageDocument(404);

      await assertPassedOver(routedPageSnapshot);

      loadDocument(serializedPage(errorPageModule, errorPageParams(404)));

      await assertPassedOver(errorPageSnapshot(404));
    });

    // The server has just answered the document with the error page.
    it("restores an error page's snapshot where live reload runs", async () => {
      globalThis.Hologram.config.liveReload = true;
      loadErrorPageDocument(404);

      await assertRestored(errorPageSnapshot(404));
    });

    it("passes over a snapshot in a document with no boot data", async () => {
      removeBlock();
      BootData.read();

      await assertPassedOver(snapshot());
    });

    for (const [name, fields] of [
      ["identity", {identityTag: "2.tag-2"}],
      ["page", {pageModule: errorPageModule}],
      ["code", {pageDigest: "page-0"}],
    ]) {
      it(`asks for no chunks of a snapshot refused for its ${name}`, async () => {
        await BackForward.restoreStartSnapshot(
          snapshot({chunkDigests: [digest], ...fields}),
        );

        sinon.assert.notCalled(requestChunksStub);
        sinon.assert.notCalled(restoreStub);
      });
    }

    // The identity changes back too, so only the end of the document's first period tells.
    it("restores nothing when the identity has changed since the snapshot was found", async () => {
      IdentityTracker.observe("2.tag-2");
      IdentityTracker.observe("1.tag-1");

      await BackForward.restoreStartSnapshot(
        snapshot({chunkDigests: [digest]}),
      );

      sinon.assert.notCalled(requestChunksStub);
      sinon.assert.notCalled(restoreStub);
    });

    it("restores nothing and asks for no chunks when a script of the document's has failed", async () => {
      ScriptRegistry.statuses.set("page-1", "failed");

      await BackForward.restoreStartSnapshot(
        snapshot({chunkDigests: [digest]}),
      );

      sinon.assert.notCalled(requestChunksStub);
      sinon.assert.notCalled(restoreStub);
    });

    it("restores nothing when one of the snapshot's chunks can't be had", async () => {
      ScriptRegistry.statuses.set(digest, "failed");

      await assertPassedOver(snapshot({chunkDigests: [digest]}));
    });

    // A reloaded document keeps the history entries before it, so Back can arrive while the chunks
    // of the snapshot it is about to restore are still loading.
    describe("while the chunks load", () => {
      let originalState, originalUrl, pageSnapshot;

      const announce = () => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: digest},
        ];

        ScriptRegistry.defineLoaded({});
      };

      beforeEach(() => {
        originalState = history.state;
        originalUrl = window.location.href;
        pageSnapshot = snapshot({chunkDigests: [digest]});
      });

      afterEach(() => {
        history.replaceState(originalState, "", originalUrl);
        BootState.waiters = [];
      });

      it("restores the snapshot only once they are in", async () => {
        const restoring = BackForward.restoreStartSnapshot(pageSnapshot);

        sinon.assert.calledOnceWithExactly(requestChunksStub, [digest]);
        sinon.assert.notCalled(restoreStub);

        announce();
        await restoring;

        sinon.assert.calledOnceWithExactly(restoreStub, pageSnapshot);
      });

      it("restores nothing when a script of the document's fails", async () => {
        const restoring = BackForward.restoreStartSnapshot(pageSnapshot);

        ScriptRegistry.statuses.set("page-1", "failed");

        announce();
        await restoring;

        sinon.assert.notCalled(restoreStub);
      });

      // The browser can have moved on before the restore starts, and the popstate comes after.
      it("restores the snapshot when the URL differs from the start and a Back or Forward comes to wait for the first render", async () => {
        history.replaceState(originalState, "", "/other-page");

        const restoring = BackForward.restoreStartSnapshot(pageSnapshot);

        BootState.waiters = [() => null];

        announce();
        await restoring;

        sinon.assert.calledOnceWithExactly(restoreStub, pageSnapshot);
      });

      // The address bar shows the URL of the entry the browser went to by then, and the page stays
      // the document's own until the first render.
      it("restores the snapshot when a Back or Forward that waits for the first render changes the URL", async () => {
        const restoring = BackForward.restoreStartSnapshot(pageSnapshot);

        history.replaceState(originalState, "", "/other-page");
        BootState.waiters = [() => null];

        announce();
        await restoring;

        sinon.assert.calledOnceWithExactly(restoreStub, pageSnapshot);
      });
    });
  });

  describe("savePageSnapshot()", () => {
    let originalHistoryId,
      originalInstanceId,
      originalInstanceToken,
      originalSwitchNumber;

    const restoreSavedPage = () => {
      PageMount.restorePageState(
        {
          componentRegistryEntries: Type.map(),
          instanceId: "saved-instance",
          instanceToken: "saved-instance-token",
          pageModule: Type.atom("Elixir.MyApp.SavedPage"),
          pageParams: Type.map(),
          scrollPosition: [0, 0],
          subscriptionReceipts: [],
        },
        null,
      );
    };

    beforeEach(() => {
      originalHistoryId = BackForward.historyId;
      originalInstanceId = App.instanceId;
      originalInstanceToken = App.instanceToken;
      originalSwitchNumber = Client.switchNumber;
    });

    afterEach(() => {
      sessionStorage.removeItem(snapshotKeyOf("history-saved-page"));

      BackForward.historyId = originalHistoryId;
      App.instanceId = originalInstanceId;
      App.instanceToken = originalInstanceToken;
      Client.switchNumber = originalSwitchNumber;

      ComponentRegistry.clear();
      PageEpochs.domEpoch = 0;
      PageEpochs.registryEpoch = 0;
    });

    it("keeps the snapshot saved before when the page raised in its mount or first render", async () => {
      restoreSavedPage();

      BackForward.historyId = "history-saved-page";
      Client.switchNumber = 3_000;
      await BackForward.savePageSnapshot(true);

      PageMount.hasFailed = true;
      Client.switchNumber = 4_000;
      await BackForward.savePageSnapshot(true);

      const savedSnapshot = Deserializer.deserialize(
        sessionStorage.getItem(snapshotKeyOf("history-saved-page")),
      );

      assert.equal(savedSnapshot.switchNumber, 3_000);
    });

    // The restored page can be left before its mount, when the page is asked for again.
    it("saves a page restored after one that raised", async () => {
      PageMount.hasFailed = true;
      restoreSavedPage();

      BackForward.historyId = "history-saved-page";
      await BackForward.savePageSnapshot(true);

      assert.isNotNull(
        sessionStorage.getItem(snapshotKeyOf("history-saved-page")),
      );
    });

    it("drops the commands that failed more than 5 seconds ago from the replies the page waits for", async () => {
      restoreSavedPage();

      BackForward.historyId = "history-saved-page";

      const epoch = PageEpochs.componentsEpoch;
      const now = 1_000_000;
      const nowStub = sinon.stub(performance, "now").returns(now);

      try {
        AwaitedReplies.add(epoch, "old_failure").failedAt = now - 5_001;
        AwaitedReplies.add(epoch, "recent_failure").failedAt = now - 5_000;
        AwaitedReplies.add(epoch, "in_flight");

        await BackForward.savePageSnapshot(true);
      } finally {
        nowStub.restore();
      }

      const savedSnapshot = Deserializer.deserialize(
        sessionStorage.getItem(snapshotKeyOf("history-saved-page")),
      );

      const expected = [
        {command: "recent_failure", failedAt: now - 5_000},
        {command: "in_flight"},
      ];

      assert.deepStrictEqual(savedSnapshot.awaitedReplies, expected);
      assert.deepStrictEqual(AwaitedReplies.list(epoch), expected);
    });

    it("saves the number of the last subscription switch", async () => {
      restoreSavedPage();

      BackForward.historyId = "history-saved-page";
      Client.switchNumber = 3_000;

      await BackForward.savePageSnapshot(true);

      const savedSnapshot = Deserializer.deserialize(
        sessionStorage.getItem(snapshotKeyOf("history-saved-page")),
      );

      assert.equal(savedSnapshot.switchNumber, 3_000);
    });
  });

  describe("takeOverPopstates()", () => {
    let getEntriesByTypeStub, reloadStub, removeEventListenerStub;

    beforeEach(() => {
      BootState.state = "pending";
      reloadStub = sinon.stub(BrowserLocation, "reload");
      removeEventListenerStub = sinon.stub(window, "removeEventListener");

      // The load's record, which a reloaded document or one loaded by Back or Forward is checked
      // against, unless a test gives one.
      getEntriesByTypeStub = sinon
        .stub(performance, "getEntriesByType")
        .returns([]);

      history.replaceState("history-current-entry", null);
    });

    afterEach(() => {
      sinon.restore();
      delete globalThis.navigation;
      delete globalThis.Hologram._documentEntry;
      delete globalThis.Hologram._pendingPopstate;
      delete globalThis.Hologram._recordPopstate;
      BootState.state = "pending";
      BootState.waiters = [];
      PageEpochs.deadEpochs.clear();
      history.replaceState(null, null);
      sessionStorage.removeItem("hologram_reload_note");
    });

    const documentUrl = () =>
      new URL("/my-document-path?a=1", window.location.href).href;

    // The shell recorded the entry the document was loaded for, unless a test says otherwise, and
    // a popstate with the entry the browser is on as the one it went to, unless the test gives one.
    const recordShell = (pendingPopstate, documentEntry = {}) => {
      const recordPopstate = () => null;

      if (pendingPopstate !== null) {
        pendingPopstate.href ??= window.location.href;
        pendingPopstate.key ??= null;
      }

      globalThis.Hologram._documentEntry = {
        href: documentUrl(),
        key: "key-document-entry",
        pathname: "/my-document-path",
        state: "history-document-entry",
        ...documentEntry,
      };

      globalThis.Hologram._pendingPopstate = pendingPopstate;
      globalThis.Hologram._recordPopstate = recordPopstate;

      return recordPopstate;
    };

    const stubLoad = (type, url = documentUrl()) => {
      getEntriesByTypeStub
        .withArgs("navigation")
        .returns([{name: url, type: type}]);
    };

    it("returns the entry the shell recorded and stops the shell's recording", () => {
      const recordPopstate = recordShell(null);

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      sinon.assert.calledOnceWithExactly(
        removeEventListenerStub,
        "popstate",
        recordPopstate,
      );

      assert.notProperty(globalThis.Hologram, "_documentEntry");
      assert.notProperty(globalThis.Hologram, "_pendingPopstate");
      assert.notProperty(globalThis.Hologram, "_recordPopstate");
      assert.deepStrictEqual(BootState.waiters, []);
    });

    // A popstate in a document loaded from history, before the runtime listens, has taken the
    // browser off the entry the document was loaded for.
    it("handles the recorded popstate once the start settles, and returns the entry the document was loaded for", async () => {
      recordShell({state: "history-current-entry"});

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: true,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      assert.equal(BootState.waiters.length, 1);
      sinon.assert.notCalled(reloadStub);

      // A failed start is the settled state whose handling needs nothing else stubbed.
      BootState.waiters[0]("failed");
      await waitForEventLoop();

      sinon.assert.calledOnce(reloadStub);
    });

    // A script pushed an entry after the press, before the runtime listened. The press is the
    // script's to follow up, and handling it would show the entry it went to under the pushed one's
    // address.
    it("leaves the recorded popstate when the browser is no longer at the address it went to", () => {
      recordShell({
        href: new URL("/my-pressed-path", window.location.href).href,
        state: "history-pressed-entry",
      });

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: false,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      assert.deepStrictEqual(BootState.waiters, []);
    });

    // The document's entry had no id, so it is known only as the one the browser left.
    it("returns no id when a popstate was recorded and the document's entry had none", () => {
      recordShell({state: "history-current-entry"}, {state: null});

      assert.isNull(BackForward.takeOverPopstates().state);
    });

    // A link to a #fragment of a freshly loaded page, followed before the runtime listened. The
    // page stays on screen, and the entry the browser is on is its own.
    it("returns the current entry as not left when a freshly loaded page jumped to a fragment of its address", () => {
      const documentHref = new URL(window.location.href);
      documentHref.hash = "my-section";

      history.replaceState(null, null);

      recordShell(
        {state: null},
        {
          href: documentHref.href,
          key: null,
          pathname: window.location.pathname,
          state: null,
        },
      );

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: window.location.pathname,
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: window.location.pathname,
        state: null,
      });
    });

    it("returns the entry as left when a freshly loaded page moved to an entry with no state at another address", () => {
      history.replaceState(null, null);

      recordShell({state: null}, {key: null, state: null});

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: true,
        key: null,
        pathname: "/my-document-path",
        state: null,
      });
    });

    it("returns the current entry when there is no shell", () => {
      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: window.location.pathname,
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: window.location.pathname,
        state: "history-current-entry",
      });

      assert.deepStrictEqual(BootState.waiters, []);
    });

    // The browser names the entry it loaded the document for, and entries are told apart by key.
    describe("where the browser has the Navigation API", () => {
      let handlePopstateEventStub;

      beforeEach(() => {
        handlePopstateEventStub = sinon.stub(
          BackForward,
          "handlePopstateEvent",
        );
        stubLoad("back_forward");
      });

      afterEach(() => {
        sessionStorage.removeItem("hologram_untagged_entries");
        BackForward.untaggedEntries = new Map();
      });

      // The tab's history holds 3 entries unless a test says otherwise, and the document was
      // loaded for the middle one.
      const stubNavigation = (currentEntry, entryCount = 3) => {
        globalThis.navigation = {
          activation: {
            entry: {index: 1, key: "key-document-entry", url: documentUrl()},
          },
          currentEntry: {url: window.location.href, ...currentEntry},
          entries: () => Array(entryCount).fill({}),
        };
      };

      // replaceState keeps the entry's key, so a rewritten address is still the document's entry.
      it("takes the entry the browser is on when it is the document's own, and leaves the recorded popstate", () => {
        recordShell({state: "history-other-entry"});
        stubNavigation({index: 1, key: "key-document-entry"});

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: false,
          isMoveHandled: false,
          key: "key-document-entry",
          pathname: window.location.pathname,
          state: "history-current-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      it("takes the shell's record when it is of the document's entry, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate);
        stubNavigation({index: 0, key: "key-current-entry"});

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: "key-document-entry",
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      it("handles the recorded popstate with the state app code gave the entry after the press", () => {
        recordShell({state: "history-current-entry"});
        stubNavigation({index: 0, key: "key-current-entry"});
        history.replaceState("app-state", null);

        BackForward.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          href: window.location.href,
          key: null,
          state: "app-state",
        });
      });

      it("leaves the recorded popstate when the browser is no longer on the entry it went to", () => {
        recordShell({key: "key-pressed-entry", state: "history-pressed-entry"});
        stubNavigation({index: 0, key: "key-current-entry"});

        assert.isFalse(BackForward.takeOverPopstates().isMoveHandled);
        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // The shell ran once the browser was on another entry.
      it("returns no id when the shell recorded another entry, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate, {
          key: "key-other-entry",
          pathname: window.location.pathname,
        });

        stubNavigation({index: 0, key: "key-current-entry"});

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: "key-document-entry",
          pathname: "/my-document-path",
          state: null,
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      describe("address of the document's entry the browser left", () => {
        let consoleErrorStub, originalHistoryId, originalHref, originalPagePath;

        beforeEach(() => {
          consoleErrorStub = sinon.stub(console, "error");
          originalHistoryId = BackForward.historyId;
          originalHref = window.location.href;
          originalPagePath = BackForward.pagePath;
        });

        afterEach(() => {
          consoleErrorStub.restore();
          history.replaceState(null, "", originalHref);
          BackForward.historyId = originalHistoryId;
          BackForward.pagePath = originalPagePath;
        });

        const entryUrl = (path) => new URL(path, window.location.href).href;

        // The start of the document's page (see Hologram.#init), then a Back or Forward to the entry the
        // document was loaded for, which shows the rewritten address.
        const startAndReturn = async (documentEntry) => {
          BackForward.pagePath = documentEntry.pathname;
          BackForward.initHistoryId(documentEntry);

          handlePopstateEventStub.restore();
          BootState.state = "rendered";
          history.replaceState(null, "", "/my-rewritten-path");
          globalThis.navigation.currentEntry = {key: "key-document-entry"};

          await BackForward.handlePopstateEvent({state: null});
        };

        const stubEntries = (entries) => {
          globalThis.navigation.entries = () => entries;
        };

        // The activation entry keeps the address the document was loaded under, and the shell ran
        // once the browser was on another entry. The entry is listed under the rewritten path,
        // which the return to it compares with.
        it("is read from the browser's list of entries when a script rewrote it and the browser left it before the shell ran", async () => {
          recordShell(
            {state: "history-current-entry"},
            {key: "key-other-entry", pathname: window.location.pathname},
          );

          stubNavigation({index: 0, key: "key-current-entry"});

          stubEntries([
            {key: "key-current-entry", url: window.location.href},
            {key: "key-document-entry", url: entryUrl("/my-rewritten-path")},
          ]);

          const documentEntry = BackForward.takeOverPopstates();

          assert.deepStrictEqual(documentEntry, {
            address: "/my-rewritten-path",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-rewritten-path",
            state: null,
          });

          await startAndReturn(documentEntry);

          assert.equal(history.state, BackForward.historyId);
          assert.equal(BackForward.untaggedEntries.size, 0);
        });

        // The shell's record holds the address from before the rewrite.
        it("is read from the browser's list of entries when a script rewrote it after the shell ran", async () => {
          recordShell({state: "history-current-entry"}, {state: null});
          stubNavigation({index: 0, key: "key-current-entry"});

          stubEntries([
            {key: "key-current-entry", url: window.location.href},
            {key: "key-document-entry", url: entryUrl("/my-rewritten-path")},
          ]);

          const documentEntry = BackForward.takeOverPopstates();

          assert.deepStrictEqual(documentEntry, {
            address: "/my-rewritten-path",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-rewritten-path",
            state: null,
          });

          await startAndReturn(documentEntry);

          assert.equal(history.state, BackForward.historyId);
          assert.equal(BackForward.untaggedEntries.size, 0);
        });

        it("is the shell's when the browser's list of entries doesn't hold the entry", () => {
          recordShell(
            {state: "history-current-entry"},
            {href: entryUrl("/my-shell-path"), pathname: "/my-shell-path"},
          );

          stubNavigation({index: 0, key: "key-current-entry"});
          stubEntries([{key: "key-current-entry", url: window.location.href}]);

          assert.equal(
            BackForward.takeOverPopstates().pathname,
            "/my-shell-path",
          );
        });

        it("is the one the document was loaded under when neither the browser's list of entries nor the shell's record holds the entry", () => {
          recordShell(
            {state: "history-current-entry"},
            {
              href: entryUrl("/my-shell-path"),
              key: "key-other-entry",
              pathname: "/my-shell-path",
            },
          );

          stubNavigation({index: 0, key: "key-current-entry"});
          stubEntries([{key: "key-current-entry", url: window.location.href}]);

          assert.equal(
            BackForward.takeOverPopstates().pathname,
            "/my-document-path",
          );
        });
      });

      // A popstate before the shell ran, or a push by a script.
      describe("move no popstate was recorded for", () => {
        beforeEach(() => {
          recordShell(null, {
            key: "key-current-entry",
            pathname: window.location.pathname,
          });
        });

        it("is a Back press when the entry is before the document's", () => {
          stubNavigation({index: 0, key: "key-current-entry"});

          assert.deepStrictEqual(BackForward.takeOverPopstates(), {
            address: "/my-document-path?a=1",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-document-path",
            state: null,
          });

          sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
            isFoundByAddress: false,
            state: "history-current-entry",
          });
        });

        it("is a Back press in a reloaded document too", () => {
          stubLoad("reload");
          stubNavigation({index: 0, key: "key-current-entry"});

          BackForward.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        it("is a Forward press when the entry is after the document's and isn't the last", () => {
          stubNavigation({index: 2, key: "key-current-entry"}, 4);

          BackForward.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        it("is a Forward press to the last entry when its state is an id Hologram made", () => {
          history.replaceState("hologram-current-entry", null);
          stubNavigation({index: 2, key: "key-current-entry"});

          BackForward.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        // A push drops the entries after the one it is made from, so the pushed entry is the last.
        it("is a script's push to the last entry when its state isn't an id Hologram made", () => {
          stubNavigation({index: 2, key: "key-current-entry"});

          const documentEntry = BackForward.takeOverPopstates();

          assert.isTrue(documentEntry.hasLeftEntry);
          assert.isFalse(documentEntry.isMoveHandled);
          sinon.assert.notCalled(handlePopstateEventStub);
        });

        // No entries the earlier page pushed come with a document loaded by a navigation.
        it("isn't looked at in a document loaded by a navigation", () => {
          stubLoad("navigate");
          stubNavigation({index: 0, key: "key-current-entry"});

          BackForward.takeOverPopstates();

          sinon.assert.notCalled(handlePopstateEventStub);
        });
      });
    });

    // The same order goes by address, against the one the document was loaded from.
    describe("where the browser has no Navigation API", () => {
      let handlePopstateEventStub;

      beforeEach(() => {
        handlePopstateEventStub = sinon.stub(
          BackForward,
          "handlePopstateEvent",
        );
      });

      it("takes the entry the browser is on when its address is the load's but for the fragment, and leaves a recorded popstate to the document's own entry", () => {
        recordShell(
          {state: "history-document-entry"},
          {href: `${window.location.href}#my-fragment`},
        );

        stubLoad("back_forward", `${window.location.href}#my-fragment`);

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: window.location.pathname,
          state: "history-current-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // Two visits of the same page, the second reloaded, and Back to the first before the start.
      it("takes the shell's record when the browser is on another entry with the load's address, and handles the recorded popstate", () => {
        recordShell(
          {state: "history-other-entry"},
          {href: window.location.href},
        );
        stubLoad("reload", window.location.href);
        history.replaceState("history-other-entry", null);

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          href: window.location.href,
          key: null,
          state: "history-other-entry",
        });
      });

      it("takes the shell's record when its address is the load's, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate);
        stubLoad("reload");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      it("returns no id when neither address is the load's", () => {
        recordShell(null, {
          href: window.location.href,
          pathname: window.location.pathname,
        });
        stubLoad("back_forward");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: null,
        });
      });

      // The address changed, which is all that is known of the move.
      it("handles a move no popstate was recorded for as a press found by address", () => {
        recordShell(null, {href: window.location.href});
        stubLoad("back_forward");

        BackForward.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });
      });

      // A change of address in a document loaded by a navigation is one a script made.
      it("takes the shell's record in a document loaded by a navigation", () => {
        recordShell(null);
        stubLoad("navigate");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // The reload a document made for a press found by address comes with the entries the press
      // left, and a change of address since is one a script made.
      it("takes the shell's record in the reload a note was left for, and removes the note", () => {
        sessionStorage.setItem("hologram_reload_note", documentUrl());
        recordShell(null);
        stubLoad("reload");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });

      // A redirect can load the reload from another address than the one it was made for.
      it("takes the shell's record in a reload from another address than its note's", () => {
        sessionStorage.setItem(
          "hologram_reload_note",
          new URL("/my-other-path?a=1#my-fragment", window.location.href).href,
        );

        recordShell(null);
        stubLoad("reload");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      it("checks a reload whose note can't be read", () => {
        const getItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "getItem")
          .throws(new DOMException("Access denied", "SecurityError"));

        recordShell(null);
        stubLoad("reload");

        try {
          BackForward.takeOverPopstates();
        } finally {
          getItemStub.restore();
        }

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });
      });

      it("checks a load by Back or Forward with a note, and removes the note", () => {
        sessionStorage.setItem("hologram_reload_note", documentUrl());
        recordShell(null);
        stubLoad("back_forward");

        BackForward.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });

        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });
    });
  });
});
