"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  encodedSubscriptionReceiptKey,
  errorsRaisedLater,
  ownUrl,
  registerWebApis,
  sinon,
  snapshotKeyOf,
  waitForEventLoop,
} from "./support/helpers.mjs";

import {
  assignedUrls,
  fetchPageStub,
  payloadFor,
  registerPageLoadHooks,
  removeBundleScripts,
  seedCurrentPage,
  serialized,
  serializedComponentRegistry,
  serializedEmptyList,
  serializedNoParams,
} from "./support/page_payloads.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import BootData from "../../assets/js/boot_data.mjs";
import BootState from "../../assets/js/boot_state.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import ClickHold from "../../assets/js/click_hold.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import EtsStorage from "../../assets/js/ets_storage.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountData from "../../assets/js/mount_data.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageTransition from "../../assets/js/page_transition.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";
import Sse from "../../assets/js/sse.mjs";
import Type from "../../assets/js/type.mjs";
import UiEvents from "../../assets/js/ui_events.mjs";
import Vdom from "../../assets/js/vdom.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

const cid1 = Type.bitstring("my_component_1");

describe("Hologram", () => {
  // The page a test starts with stands under the address bar's URL. The runtime sets the failure
  // handler when the document starts, which runs once per file.
  beforeEach(() => {
    BackForward.isPageAtLocation = true;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = true;
    BackForward.pageUrl = ownUrl();

    ScriptRegistry.failureHandler = (digest) =>
      PageCode.handleScriptFailure(digest);
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    BackForward.isPageAtLocation = false;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = false;
    BackForward.pageUrl = null;

    ScriptRegistry.failureHandler = null;
    ScriptRegistry.paths.clear();
  });

  // A navigation that fails records its epoch dead for the rest of the session, and every later
  // dispatch stamped with that epoch is dropped. Left in place, a test's failed navigation would
  // decide the outcome of whichever test reuses the epoch next.
  afterEach(() => PageEpochs.deadEpochs.clear());

  describe("showing and mounting a page", () => {
    registerPageLoadHooks();

    // The tab keeps the code it holds, whatever digest the server serves the page under now.
    describe("the digest recorded for a page's code", () => {
      let assetManifest,
        assetPathEntries,
        dataLayer,
        frames,
        pageCount = 0,
        pageModule,
        sandbox;

      // The module differs in each test, since the tab holds the code of a page it has mounted.
      const visit = async (pageDigest) => {
        await Navigation.loadNewPage("/target", {
          ...payloadFor(pageDigest),
          pageModule: serialized(pageModule),
        });

        frames.splice(0).forEach((frame) => frame());

        ScriptRegistry.statuses.set(pageDigest, "loaded");
        MountGate.settle();

        frames.splice(0).forEach((frame) => frame());
      };

      beforeEach(() => {
        pageCount += 1;

        pageModule = Type.atom(
          `Elixir.Hologram.Test.Fixtures.RecordedPage${pageCount}`,
        );

        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        assetManifest = globalThis.Hologram.assetManifest;
        assetPathEntries = AssetPathRegistry.entries;
        globalThis.Hologram.assetManifest = {};

        dataLayer = {
          actorKeyChanges: () => 0,
          closeBatch: sinon.spy(),
          discardBatch: sinon.spy(),
          ingestMountData: sinon.spy(),
          pageAnswers: () => [],
          pageCounts: () => [],
          restore: sinon.spy(),
          saved: async () => null,
          stopped: () => false,
        };

        Hologram.dataLayer = dataLayer;

        sandbox = sinon.createSandbox();
        sandbox.stub(PageRender, "render");
        sandbox.stub(ActionScheduler, "queueServerInits");
        sandbox.stub(ActionScheduler, "queueSelfEchoes");
        sandbox.stub(Sse, "start");
        sandbox.stub(history, "pushState");

        seedCurrentPage();
      });

      afterEach(() => {
        sandbox.restore();
        delete window.requestAnimationFrame;
        globalThis.Hologram.assetManifest = assetManifest;
        globalThis.Hologram.config.liveReload = false;
        AssetPathRegistry.entries = assetPathEntries;
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();
        Hologram.dataLayer = null;
        PageTransition.isPageShown = false;
        PageRender.virtualDocument = null;
        ComponentRegistry.clear();
        removeBundleScripts();
      });

      it("is the one a page's first visit loaded", async () => {
        await visit("first");

        sinon.assert.calledOnce(dataLayer.ingestMountData);
        assert.equal(LiveReload.heldPageDigest(pageModule), "first");
      });

      it("stays when the page is visited again after a deploy", async () => {
        await visit("first");
        await visit("second");

        sinon.assert.calledTwice(dataLayer.ingestMountData);
        assert.equal(LiveReload.heldPageDigest(pageModule), "first");
      });

      it("has the page loaded afresh where live reload rebuilt it", async () => {
        globalThis.Hologram.config.liveReload = true;

        await visit("first");
        await visit("second");

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        sinon.assert.calledOnce(dataLayer.ingestMountData);
      });

      it("has the page shown in the app where live reload left it as it was", async () => {
        globalThis.Hologram.config.liveReload = true;

        await visit("first");
        await visit("first");

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledTwice(dataLayer.ingestMountData);
      });

      it("is the document's for the page its first mount shows", async () => {
        const bootFieldNames = [
          "csrfToken",
          "identityTag",
          "initialChunkDigests",
          "initialPageDigest",
          "instanceId",
          "replicaId",
          "replicaToken",
        ];

        const bootFields = Object.fromEntries(
          bootFieldNames.map((name) => [name, globalThis.Hologram[name]]),
        );

        const block = document.createElement("script");
        block.type = "application/json";
        block.id = "hologram-boot-data";

        block.textContent = JSON.stringify({
          assetManifest: {},
          chunks: [],
          componentRegistry: serializedComponentRegistry,
          pageDigest: "document",
          pageModule: serialized(pageModule),
          pageParams: serializedNoParams,
          selfEchoes: serializedEmptyList,
          subReceiptAdds: serializedEmptyList,
          subReceiptDrops: serializedEmptyList,
        });

        document.body.appendChild(block);

        try {
          BootData.read();

          Hologram.mountDocument();

          ScriptRegistry.statuses.set("document", "loaded");
          MountGate.settle();

          sinon.assert.calledOnce(dataLayer.ingestMountData);
          assert.equal(LiveReload.heldPageDigest(pageModule), "document");
        } finally {
          block.remove();
          BootData.read();

          for (const name of bootFieldNames) {
            globalThis.Hologram[name] = bootFields[name];
          }
        }
      });
    });

    // A navigation to a page the server rendered for another user, after a login made outside
    // Hologram: the mount takes up that user. What the page's own scripts dispatched while it
    // was being shown was dispatched for that page, so it still runs.
    describe("a mount that takes up another user", () => {
      let actorKeyChanges,
        assetManifest,
        assetPathEntries,
        executeActionStub,
        frames,
        mountActorKeyChanges,
        pageModule,
        sandbox,
        warnStub;

      let pageCount = 0;

      const actionNamed = (name) =>
        Type.actionStruct({
          name: Type.atom(name),
          params: Type.map(),
          target: Type.bitstring("page"),
        });

      const runFrames = () => frames.splice(0).forEach((frame) => frame());

      beforeEach(() => {
        pageCount += 1;

        pageModule = Type.atom(
          `Elixir.Hologram.Test.Fixtures.UserChangePage${pageCount}`,
        );

        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);

        assetManifest = globalThis.Hologram.assetManifest;
        assetPathEntries = AssetPathRegistry.entries;
        globalThis.Hologram.assetManifest = {};

        actorKeyChanges = 0;
        mountActorKeyChanges = 1;

        Hologram.dataLayer = {
          actorKeyChanges: () => actorKeyChanges,
          ingestMountData: () => {
            actorKeyChanges += mountActorKeyChanges;
          },
          pageAnswers: () => [],
          pageCounts: () => [],
          reconnectIfFollowed: () => null,
          restore: () => null,
          saved: async () => null,
          stopped: () => false,
        };

        sandbox = sinon.createSandbox();
        executeActionStub = sandbox.stub(ActionRunner, "execute");
        sandbox.stub(PageRender, "render");
        sandbox.stub(ActionScheduler, "queueServerInits");
        sandbox.stub(ActionScheduler, "queueSelfEchoes");
        sandbox.stub(Sse, "start");
        sandbox.stub(history, "pushState");
        warnStub = sandbox.stub(console, "warn");

        ActionQueue.entries = [];
        seedCurrentPage();
      });

      afterEach(() => {
        sandbox.restore();
        delete window.requestAnimationFrame;
        globalThis.Hologram.assetManifest = assetManifest;
        AssetPathRegistry.entries = assetPathEntries;
        ActionQueue.entries = [];
        Hologram.dataLayer = null;
        PageTransition.isPageShown = false;
        PageRender.virtualDocument = null;
        ComponentRegistry.clear();
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();
        removeBundleScripts();
      });

      it("runs what the page dispatched while it was shown, until the user changes again", async () => {
        await Navigation.loadNewPage("/target", {
          ...payloadFor("user-change"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        // The page's scripts have run, and what they dispatched waits for the mount.
        const epoch = PageEpochs.domEpoch;
        ActionScheduler.enqueue(actionNamed("page_action"), epoch);

        // A click on the left page's markup is still dropped, as it would be with no user change.
        ActionScheduler.enqueue(actionNamed("left_page_action"), epoch - 1);

        ScriptRegistry.statuses.set("user-change", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 1);

        sinon.assert.calledOnceWithExactly(
          executeActionStub,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action dispatched on a page that has been left:",
          ":left_page_action",
        );

        // Another change of user after the mount drops what the page dispatched before it.
        actorKeyChanges = 2;
        ActionScheduler.enqueue(actionNamed("later_page_action"), epoch, 0);

        sinon.assert.calledOnce(executeActionStub);

        sinon.assert.calledWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":later_page_action",
        );
      });

      it("runs what the page dispatched while it was shown when the tab took up its user before the mount", async () => {
        // The tab takes up the page's user while the page's code loads, from the stream or a
        // handshake, so the mount itself moves the count no further.
        mountActorKeyChanges = 0;

        await Navigation.loadNewPage("/target", {
          ...payloadFor("user-change-early"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        const epoch = PageEpochs.domEpoch;
        ActionScheduler.enqueue(actionNamed("page_action"), epoch);

        actorKeyChanges = 1;

        // Dispatched after the tab took up the page's user.
        ActionScheduler.enqueue(actionNamed("later_page_action"), epoch);

        ScriptRegistry.statuses.set("user-change-early", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 1);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledWithExactly(
          executeActionStub.firstCall,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledWithExactly(
          executeActionStub.secondCall,
          actionNamed("later_page_action"),
          epoch,
          1,
        );

        sinon.assert.notCalled(warnStub);

        // Another change of user after the mount drops what the page dispatched before it.
        actorKeyChanges = 2;
        ActionScheduler.enqueue(actionNamed("last_page_action"), epoch, 0);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":last_page_action",
        );
      });

      it("runs a broadcast that arrives once the page is mounted", async () => {
        const originalComponentsEpoch = PageEpochs.componentsEpoch;

        try {
          await Navigation.loadNewPage("/target", {
            ...payloadFor("broadcast-after-mount"),
            pageModule: serialized(pageModule),
          });

          runFrames();

          ScriptRegistry.statuses.set("broadcast-after-mount", "loaded");
          MountGate.settle();
          runFrames();

          const broadcast = actionNamed("broadcast_action");
          ActionScheduler.schedulePushed(broadcast, []);
          await waitForEventLoop();

          sinon.assert.calledOnceWithExactly(
            executeActionStub,
            broadcast,
            PageEpochs.domEpoch,
            actorKeyChanges,
          );

          sinon.assert.notCalled(warnStub);
        } finally {
          PageEpochs.componentsEpoch = originalComponentsEpoch;
        }
      });

      // A pushed action was sent for the user the tab followed when it arrived, whatever its epoch.
      it("drops what the server pushed with the page's epoch before a mount that takes up another user", async () => {
        await Navigation.loadNewPage("/target", {
          ...payloadFor("user-change-pushed"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        const epoch = PageEpochs.domEpoch;
        ActionScheduler.enqueue(actionNamed("pushed_action"), epoch, 0, true);
        ActionScheduler.enqueue(actionNamed("page_action"), epoch, 0);

        ScriptRegistry.statuses.set("user-change-pushed", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 1);

        sinon.assert.calledOnceWithExactly(
          executeActionStub,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":pushed_action",
        );
      });

      it("runs what the page dispatched between two changes of user during its transition", async () => {
        await Navigation.loadNewPage("/target", {
          ...payloadFor("user-change-twice"),
          pageModule: serialized(pageModule),
        });

        runFrames();

        const epoch = PageEpochs.domEpoch;
        ActionScheduler.enqueue(actionNamed("page_action"), epoch);

        // The tab takes up one user while the page's code loads, then the mount takes up another.
        actorKeyChanges = 1;
        ActionScheduler.enqueue(actionNamed("later_page_action"), epoch);

        ScriptRegistry.statuses.set("user-change-twice", "loaded");
        MountGate.settle();
        runFrames();

        assert.equal(actorKeyChanges, 2);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledWithExactly(
          executeActionStub.firstCall,
          actionNamed("page_action"),
          epoch,
          0,
        );

        sinon.assert.calledWithExactly(
          executeActionStub.secondCall,
          actionNamed("later_page_action"),
          epoch,
          1,
        );

        sinon.assert.notCalled(warnStub);

        // Another change of user after the mount drops what the page dispatched before it.
        actorKeyChanges = 3;
        ActionScheduler.enqueue(actionNamed("last_page_action"), epoch, 1);

        sinon.assert.calledTwice(executeActionStub);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          ":last_page_action",
        );
      });
    });

    describe("a page described for an identity that has since changed", () => {
      let frames, pushStateStub, reloadStub, settlingStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        pushStateStub = sinon.stub(history, "pushState");
        reloadStub = sinon.stub(BrowserLocation, "reload");
        settlingStub = sinon.stub(Client, "settleIdentity").resolves();
        IdentityTracker.init("1.tag-1");
      });

      afterEach(() => {
        settlingStub.restore();
        reloadStub.restore();
        pushStateStub.restore();
        delete window.requestAnimationFrame;
        clearIdentityTracker();
        removeBundleScripts();
      });

      describe("when the user changes while its code loads", () => {
        let dataLayer;

        const showPage = async (pageDigest, fields = {}) => {
          await Navigation.loadNewPage("/target", {
            ...payloadFor(pageDigest),
            actorKey: "u1",
            identityPeriod: IdentityTracker.period,
            syncRows: {},
            ...fields,
          });

          frames.splice(0).forEach((frame) => frame());
        };

        const bundleArrives = (pageDigest) => {
          ScriptRegistry.statuses.set(pageDigest, "loaded");
          MountGate.settle();
        };

        // A mount that stops at its first step, before it registers the page for the tests after.
        const bundleArrivesAndMountRaises = (pageDigest) => {
          const recording = sinon
            .stub(LiveReload, "recordPageBundle")
            .throws(new Error("mount failed"));

          try {
            assert.throws(() => bundleArrives(pageDigest), "mount failed");
          } finally {
            recording.restore();
            Hologram.isMounting = false;
          }
        };

        beforeEach(() => {
          seedCurrentPage();

          dataLayer = {
            actorKeyChanges: () => 0,
            closeBatch: sinon.spy(),
            discardBatch: sinon.spy(),
            holdsOtherUser: sinon.stub().returns(true),
            ingestMountData: sinon.spy(),
            mountRestoredPage: sinon.stub(),
            pageAnswers: () => [],
            pageCounts: () => [],
            reconnectIfFollowed: sinon.spy(),
            restore: sinon.spy(),
            restoreAnswers: sinon.spy(),
            restoreCounts: sinon.spy(),
            stopped: () => false,
          };

          Hologram.dataLayer = dataLayer;
          sinon.stub(history, "replaceState");
        });

        afterEach(() => {
          history.replaceState.restore();
          Hologram.dataLayer = null;
          PageRender.virtualDocument = null;
          PageEpochs.domEpoch = 0;
          PageEpochs.registryEpoch = 0;
        });

        it("asks for the page again rather than mounting the previous user's", async () => {
          await showPage("stale-5");

          IdentityTracker.observe("2.tag-2");
          bundleArrives("stale-5");

          sinon.assert.calledOnce(fetchPageStub);
          sinon.assert.notCalled(dataLayer.ingestMountData);
          sinon.assert.notCalled(dataLayer.restore);
          sinon.assert.notCalled(reloadStub);
          assert.deepStrictEqual(assignedUrls, []);
        });

        // An error page has no address of its own, and the user who signed in may get the page.
        it("asks for the requested page when the one that waits is an error page", async () => {
          const deniedPageModule = Type.alias(
            "Hologram.Test.Fixtures.DeniedPage",
          );

          const deniedPageParams = Type.map([
            [Type.atom("id"), Type.integer(7)],
          ]);

          await showPage("stale-12", {
            requestedPage: {
              pageModule: serialized(deniedPageModule),
              pageParams: serialized(deniedPageParams),
            },
          });

          IdentityTracker.observe("2.tag-2");
          bundleArrives("stale-12");

          sinon.assert.calledOnce(fetchPageStub);

          assert.deepStrictEqual(
            fetchPageStub.firstCall.args[0],
            Type.tuple([deniedPageModule, deniedPageParams]),
          );
        });

        // The visitor asked for another page meanwhile, which takes over from this one's.
        it("leaves the page asked for meanwhile to its own request", async () => {
          await showPage("stale-7");

          const loading = sinon.stub(Navigation, "loadNewPage");

          try {
            IdentityTracker.observe("2.tag-2");
            bundleArrives("stale-7");

            sinon.assert.calledOnce(fetchPageStub);
            const answer = fetchPageStub.lastCall.args[1];

            Navigation.count += 1;

            await answer({identityPeriod: null});

            sinon.assert.notCalled(loading);
          } finally {
            loading.restore();
          }
        });

        it("mounts a page of an ended period for the user the tab holds", async () => {
          dataLayer.holdsOtherUser.returns(false);

          await showPage("stale-6");

          IdentityTracker.observe("2.tag-2");

          bundleArrivesAndMountRaises("stale-6");

          sinon.assert.notCalled(fetchPageStub);
        });

        // The snapshot says nothing about whose it is, so its period ending is enough.
        describe("for a restored snapshot", () => {
          const snapshotModule = Type.alias(
            "Hologram.Test.Fixtures.RestoredPage",
          );

          const pageSnapshot = (scrollPosition, pageDigest) => ({
            chunkDigests: [],
            componentRegistryEntries: Type.map(),
            identityPeriod: IdentityTracker.period,
            instanceId: "restored-instance",
            pageDigest: pageDigest,
            pageModule: snapshotModule,
            pageParams: Type.map(),
            scrollPosition: scrollPosition,
            subscriptionReceipts: [],
            url: ownUrl(),
          });

          let digestStub, instanceId, restoring;

          // The restore waits for the page's bundle, which restoredBundleArrives() brings.
          const restore = async (
            historyId,
            digest,
            scrollPosition = [0, 0],
          ) => {
            sessionStorage.setItem(
              snapshotKeyOf(historyId),
              Serializer.serialize(
                pageSnapshot(scrollPosition, digest),
                "client",
              ),
            );

            digestStub.callsFake((_module, onSuccess) => onSuccess(digest));

            restoring = BackForward.handlePopstateEvent({state: historyId});
            await waitForEventLoop();
          };

          const restoredBundleArrives = async (pageDigest) => {
            globalThis.Hologram.pendingScripts = [
              {define: () => null, digest: pageDigest},
            ];

            ScriptRegistry.defineLoaded({});

            await restoring;
          };

          beforeEach(() => {
            instanceId = App.instanceId;
            digestStub = sinon.stub(Client, "fetchPageDigest");
            dataLayer.saved = sinon.stub().resolves(null);
          });

          afterEach(() => {
            digestStub.restore();
            sessionStorage.clear();
            App.instanceId = instanceId;
            document.head
              .querySelectorAll('script[src*="RestoredPage"]')
              .forEach((script) => script.remove());
          });

          it("takes the page as rendered for the previous user when none rendered since the move", async () => {
            const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
            const mountWhenReady = sinon.stub(Hologram, "mountWhenReady");
            dataLayer.isRenderedForPreviousUser = true;

            try {
              await restore("history-snapshot-5", "restored-5");
              await restoredBundleArrives("restored-5");
            } finally {
              mark.restore();
              mountWhenReady.restore();
            }

            sinon.assert.calledOnce(mountWhenReady);
            sinon.assert.calledOnce(mark);
          });

          it("takes the page as it was saved when a page rendered since the move", async () => {
            const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
            const mountWhenReady = sinon.stub(Hologram, "mountWhenReady");
            dataLayer.isRenderedForPreviousUser = false;

            try {
              await restore("history-snapshot-6", "restored-6");
              await restoredBundleArrives("restored-6");
            } finally {
              mark.restore();
              mountWhenReady.restore();
            }

            sinon.assert.calledOnce(mountWhenReady);
            sinon.assert.notCalled(mark);
          });

          it("asks for the entry's page rather than mounting the old user's state", async () => {
            await restore("history-snapshot-1", "restored-1");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-1");

            sinon.assert.calledOnce(fetchPageStub);

            assert.deepStrictEqual(
              fetchPageStub.firstCall.args[0].data[0],
              snapshotModule,
            );

            sinon.assert.notCalled(dataLayer.restore);
            sinon.assert.notCalled(reloadStub);
          });

          // Both pages hold a "page" component, so the cid alone doesn't tell them apart.
          it("drops a broadcast that arrives while the page's bundle loads, and keeps one that arrives once the page is restored", async () => {
            const executeAction = sinon.stub(ActionRunner, "execute");
            const mountWhenReady = sinon.stub(Hologram, "mountWhenReady");
            const warn = sinon.stub(console, "warn");

            const broadcastNamed = (name) =>
              Type.actionStruct({
                name: Type.atom(name),
                params: Type.map(),
                target: Type.bitstring("page"),
              });

            ActionQueue.entries = [];
            PageEpochs.componentsEpoch = PageEpochs.registryEpoch;

            try {
              await restore("history-snapshot-7", "restored-7");

              ActionScheduler.schedulePushed(broadcastNamed("early"), []);
              await waitForEventLoop();

              assert.deepStrictEqual(ActionQueue.entries, []);

              sinon.assert.calledOnceWithExactly(
                warn,
                "Hologram: dropped an action dispatched on a page that has been left:",
                ":early",
              );

              await restoredBundleArrives("restored-7");

              ActionScheduler.schedulePushed(broadcastNamed("late"), []);
              await waitForEventLoop();

              sinon.assert.calledOnce(mountWhenReady);
              sinon.assert.calledOnce(warn);
              sinon.assert.notCalled(executeAction);

              assert.deepStrictEqual(ActionQueue.entries, [
                {
                  action: broadcastNamed("late"),
                  epoch: PageEpochs.registryEpoch,
                  actorKeyChanges: 0,
                  isPushed: true,
                },
              ]);
            } finally {
              ActionQueue.entries = [];
              PageEpochs.componentsEpoch = 0;
              warn.restore();
              mountWhenReady.restore();
              executeAction.restore();
            }
          });

          // The answers are the left page's, and no mount data comes to say it was left. The call
          // raises so the mount stops there, before it registers the page for the tests after.
          it("mounts the restored page in the left one's place", async () => {
            dataLayer.mountRestoredPage.throws(new Error("mount failed"));

            await restore("history-snapshot-answers", "restored-answers");

            sinon.assert.notCalled(dataLayer.mountRestoredPage);

            let error = null;

            try {
              await restoredBundleArrives("restored-answers");
            } catch (caught) {
              error = caught;
            } finally {
              Hologram.isMounting = false;
            }

            assert.strictEqual(error?.message, "mount failed");
            sinon.assert.calledOnce(dataLayer.mountRestoredPage);
          });

          // A page that never got to mount left its data behind.
          it("doesn't mistake a page it took over from for the one to ask for", async () => {
            await showPage("abandoned-1");
            await restore("history-snapshot-2", "restored-2");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-2");

            sinon.assert.calledOnce(fetchPageStub);

            assert.deepStrictEqual(
              fetchPageStub.firstCall.args[0].data[0],
              snapshotModule,
            );
          });

          // The page that answers is the one left next, and is saved where it was scrolled to.
          it("doesn't take the position of the restore it gave up on for the page that answers", async () => {
            await restore("history-snapshot-4", "restored-4", [0, 640]);

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-4");

            await fetchPageStub.firstCall.args[1]({
              ...payloadFor("restored-answer-4"),
              actorKey: "u2",
              identityPeriod: IdentityTracker.period,
              syncRows: {},
            });

            frames.splice(0).forEach((frame) => frame());

            // Stopped right after the ingest, before the page is registered for the tests after.
            // The page that answers holds the registry by then, so leaving it saves it.
            dataLayer.ingestMountData = sinon
              .stub()
              .throws(new Error("mount failed"));

            try {
              assert.throws(
                () => bundleArrives("restored-answer-4"),
                "mount failed",
              );
            } finally {
              Hologram.isMounting = false;
            }

            Hologram.handleBeforeunloadEvent();

            const savedSnapshot = Deserializer.deserialize(
              sessionStorage.getItem(snapshotKeyOf(BackForward.historyId)),
            );

            assert.deepStrictEqual(savedSnapshot.scrollPosition, [0, 0]);
          });

          // The restore it gave up on must not make the page it asked for skip its mount data.
          it("mounts the page that answers with that page's data", async () => {
            await restore("history-snapshot-3", "restored-3");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-3");

            const freshRows = {
              put_entity: {"App.Task": [{id: "t2", title: "Bob's task"}]},
            };

            await fetchPageStub.firstCall.args[1]({
              ...payloadFor("restored-answer"),
              actorKey: "u2",
              identityPeriod: IdentityTracker.period,
              syncRows: freshRows,
            });

            frames.splice(0).forEach((frame) => frame());

            // Stopped right after the ingest, before the page is registered for the tests after.
            dataLayer.ingestMountData = sinon
              .stub()
              .throws(new Error("mount failed"));

            try {
              assert.throws(
                () => bundleArrives("restored-answer"),
                "mount failed",
              );
            } finally {
              Hologram.isMounting = false;
            }

            sinon.assert.calledOnceWithMatch(dataLayer.ingestMountData, {
              actorKey: "u2",
              pageDigest: "restored-answer",
              syncRows: freshRows,
            });
          });
        });

        // A page whose point is lost on the way still mounts, its rows giving way to the stored
        // ones, so only a test notices it gone.
        it("mounts a page of the same user with the point its render read at", async () => {
          dataLayer.holdsOtherUser.returns(false);

          await Navigation.loadNewPage("/target", {
            ...payloadFor("pointed-1"),
            actorKey: "u1",
            identityPeriod: IdentityTracker.period,
            syncLogSeq: "9007199254740995",
            syncPoint: "9007199254740993",
            syncPolicyDigest: "p0",
            syncRebuildSeq: 3,
            syncRows: {},
            syncTokensDigest: "digest-1",
          });

          frames.splice(0).forEach((frame) => frame());

          // Stopped right after the ingest, before the page is registered for the tests after.
          dataLayer.ingestMountData = sinon
            .stub()
            .throws(new Error("mount failed"));

          try {
            assert.throws(() => bundleArrives("pointed-1"), "mount failed");
          } finally {
            Hologram.isMounting = false;
          }

          sinon.assert.calledOnceWithMatch(dataLayer.ingestMountData, {
            pageDigest: "pointed-1",
            syncLogSeq: "9007199254740995",
            syncPoint: "9007199254740993",
            syncPolicyDigest: "p0",
            syncRebuildSeq: 3,
            syncTokensDigest: "digest-1",
          });
        });

        it("replaces the stream of a mount that raises", async () => {
          dataLayer.holdsOtherUser.returns(false);

          await showPage("stale-7");

          bundleArrivesAndMountRaises("stale-7");

          sinon.assert.calledOnce(dataLayer.reconnectIfFollowed);
        });
      });
    });

    describe("the page an error page is shown in place of", () => {
      // A module of its own: the mount registers it, and the neighbouring tests rely on theirs not
      // being registered.
      const errorPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.NavigatedErrorPage",
      );

      const requestedPage = {
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.DeniedPage"),
        pageParams: Type.map([[Type.atom("id"), Type.integer(7)]]),
      };

      const errorPagePayload = (fields = {}) => ({
        ...payloadFor("error-page"),
        pageModule: serialized(errorPageModule),
        ...fields,
      });

      const requestedPageFields = {
        pageModule: serialized(requestedPage.pageModule),
        pageParams: serialized(requestedPage.pageParams),
      };

      // Loads the page and has its bundle announce itself, so that the mount runs, up to its frame.
      // Only the frame that shows the page runs.
      const mountPage = async (payload) => {
        window.requestAnimationFrame = (callback) => {
          window.requestAnimationFrame = () => {};
          callback();
        };

        await Navigation.loadNewPage("/target", payload);

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: payload.pageDigest},
        ];

        ScriptRegistry.defineLoaded({});
        MountGate.settle();
      };

      let assetPathEntries, originalHistoryId, originalPagePath;

      beforeEach(() => {
        assetPathEntries = AssetPathRegistry.entries;
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
        globalThis.Hologram.assetManifest = {};
        sinon.stub(window, "scrollTo");
        sinon.stub(Sse, "start");
        seedCurrentPage();
      });

      afterEach(async () => {
        // The tab shows a page that is not an error page again.
        await mountPage(errorPagePayload());

        window.scrollTo.restore();
        Sse.start.restore();
        delete window.requestAnimationFrame;
        delete globalThis.Hologram.assetManifest;
        AssetPathRegistry.entries = assetPathEntries;
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        PageRender.virtualDocument = null;
        LiveReload.pageBundleDigests.delete(errorPageModule.value);
        removeBundleScripts();
        sessionStorage.clear();
        ComponentRegistry.clear();
      });

      it("is known once the error page mounts", async () => {
        await mountPage(errorPagePayload({requestedPage: requestedPageFields}));

        assert.deepStrictEqual(
          MountedPage.requestedPageModule(),
          requestedPage.pageModule,
        );
      });

      it("is none once another page mounts after the error page", async () => {
        await mountPage(errorPagePayload({requestedPage: requestedPageFields}));
        await mountPage(errorPagePayload());

        assert.isNull(MountedPage.requestedPageModule());
      });

      it("is in the snapshot of the error page when it is left", async () => {
        await mountPage(errorPagePayload({requestedPage: requestedPageFields}));

        const nextPayload = errorPagePayload();
        const serializeSpy = sinon.spy(Serializer, "serialize");

        try {
          await mountPage(nextPayload);

          const snapshot = serializeSpy.firstCall.args[0];

          assert.deepStrictEqual(snapshot.pageModule, errorPageModule);
          assert.deepStrictEqual(snapshot.requestedPage, requestedPage);
        } finally {
          serializeSpy.restore();
        }
      });
    });

    // The page's adds and drops were worked out from the receipts its request claimed. What went
    // into the registry since - a late reply of the page left - goes.
    describe("the receipts the page mounts with", () => {
      // A module of its own: the mount registers it, and the neighbouring tests rely on theirs not
      // being registered.
      const receiptsPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.ReceiptsPage",
      );

      const receipt = (channel, token) =>
        Type.tuple([Type.atom(channel), Type.bitstring("layout"), token]);

      const keptReceipt = receipt("kept", Type.bitstring("token-kept"));
      const droppedReceipt = receipt(
        "dropped",
        Type.bitstring("token-dropped"),
      );
      const lateReceipt = receipt("late", Type.bitstring("token-late"));
      const addedReceipt = receipt("added", Type.bitstring("token-added"));
      const grantedReceipt = receipt(
        "granted",
        Type.bitstring("token-granted"),
      );
      const revokedReceipt = receipt(
        "revoked",
        Type.bitstring("token-revoked"),
      );
      const staleReceipt = receipt("refreshed", Type.bitstring("token-stale"));
      const freshReceipt = receipt("refreshed", Type.bitstring("token-fresh"));

      const key = (channel) =>
        encodedSubscriptionReceiptKey(Type.atom(channel), "layout");

      const receiptsPagePayload = (fields = {}) => ({
        ...payloadFor("receipts-page"),
        pageModule: serialized(receiptsPageModule),
        ...fields,
      });

      // Loads the page and has its bundle announce itself, so that the mount runs, up to its frame.
      // Only the frame that shows the page runs.
      const mountPage = async (payload) => {
        window.requestAnimationFrame = (callback) => {
          window.requestAnimationFrame = () => {};
          callback();
        };

        await Navigation.loadNewPage("/target", payload);

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: payload.pageDigest},
        ];

        ScriptRegistry.defineLoaded({});
        MountGate.settle();
      };

      let assetPathEntries, originalHistoryId, originalPagePath;

      beforeEach(async () => {
        assetPathEntries = AssetPathRegistry.entries;
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;
        globalThis.Hologram.assetManifest = {};
        sinon.stub(window, "scrollTo");
        sinon.stub(Sse, "start");
        seedCurrentPage();

        // What the request claimed.
        App.subscriptionReceiptRegistry.entries.clear();

        App.subscriptionReceiptRegistry.merge(
          Type.list([
            keptReceipt,
            droppedReceipt,
            revokedReceipt,
            staleReceipt,
          ]),
          Type.list(),
        );

        const claimedSubReceipts = App.subscriptionReceiptRegistry.claim();

        // What a late reply of the page left did meanwhile: an add, and a drop of a receipt the
        // page mounted now keeps.
        App.subscriptionReceiptRegistry.merge(
          Type.list([lateReceipt]),
          Type.list([
            Type.tuple([Type.atom("kept"), Type.bitstring("layout")]),
          ]),
        );

        // What the live connection sent meanwhile: a grant, a drop and a refresh.
        App.subscriptionReceiptRegistry.mergeStreamed(
          Type.list([grantedReceipt, freshReceipt]),
          Type.list([
            Type.tuple([Type.atom("revoked"), Type.bitstring("layout")]),
          ]),
        );

        await mountPage(
          receiptsPagePayload({
            claimedSubReceipts: claimedSubReceipts,
            subReceiptAdds: serialized(Type.list([addedReceipt])),
            subReceiptDrops: serialized(
              Type.list([
                Type.tuple([Type.atom("dropped"), Type.bitstring("layout")]),
              ]),
            ),
          }),
        );
      });

      afterEach(() => {
        window.scrollTo.restore();
        Sse.start.restore();
        delete window.requestAnimationFrame;
        delete globalThis.Hologram.assetManifest;
        AssetPathRegistry.entries = assetPathEntries;
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        PageRender.virtualDocument = null;
        LiveReload.pageBundleDigests.delete(receiptsPageModule.value);
        removeBundleScripts();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.subscriptionReceiptRegistry.entries.clear();
        App.subscriptionReceiptRegistry.releaseClaims();
      });

      it("leave out a receipt that went into the registry after the request", () => {
        assert.isFalse(
          App.subscriptionReceiptRegistry.entries.has(key("late")),
        );
      });

      it("keep a claimed receipt the page keeps", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("kept")),
          keptReceipt,
        );
      });

      it("leave out a claimed receipt the page drops", () => {
        assert.isFalse(
          App.subscriptionReceiptRegistry.entries.has(key("dropped")),
        );
      });

      it("hold the receipts the page adds", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("added")),
          addedReceipt,
        );
      });

      it("hold a receipt the live connection granted after the request", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("granted")),
          grantedReceipt,
        );
      });

      it("leave out a receipt the live connection dropped after the request", () => {
        assert.isFalse(
          App.subscriptionReceiptRegistry.entries.has(key("revoked")),
        );
      });

      it("hold a receipt the live connection refreshed after the request as refreshed", () => {
        assert.deepStrictEqual(
          App.subscriptionReceiptRegistry.entries.get(key("refreshed")),
          freshReceipt,
        );
      });

      // No page fetched before the mount is mounted after it.
      it("leave no claims behind", () => {
        assert.equal(App.subscriptionReceiptRegistry.claims.size, 0);
      });

      describe("binding them on the server", () => {
        let bindStub, boundKeys, epochs;

        const mountNextPage = (fields = {}) =>
          mountPage(
            receiptsPagePayload({
              claimedSubReceipts: App.subscriptionReceiptRegistry.claim(),
              subReceiptAdds: serialized(Type.list([lateReceipt])),
              subReceiptDrops: serialized(
                Type.list([
                  Type.tuple([Type.atom("added"), Type.bitstring("layout")]),
                ]),
              ),
              ...fields,
            }),
          );

        beforeEach(() => {
          boundKeys = null;
          epochs = null;

          bindStub = sinon.stub(Client, "bindSubscriptions").callsFake(() => {
            boundKeys = [...App.subscriptionReceiptRegistry.entries.keys()];

            epochs = {
              dom: PageEpochs.domEpoch,
              registry: PageEpochs.registryEpoch,
            };
          });
        });

        afterEach(() => bindStub.restore());

        it("is done by the mount of a prefetched page, with the receipts it mounts with", async () => {
          await mountNextPage({isPrefetched: true});

          sinon.assert.calledOnce(bindStub);
          sinon.assert.calledWithExactly(bindStub, epochs.registry);
          assert.equal(epochs.dom, epochs.registry);

          assert.sameMembers(boundKeys, [
            key("granted"),
            key("kept"),
            key("late"),
            key("refreshed"),
          ]);
        });

        // Its request has bound them.
        it("isn't done by the mount of a page a navigation fetched", async () => {
          await mountNextPage();

          assert.isTrue(
            App.subscriptionReceiptRegistry.entries.has(key("late")),
          );

          sinon.assert.notCalled(bindStub);
        });

        it("isn't done by the mount of a restored page", async () => {
          await mountNextPage({isPrefetched: true});
          bindStub.resetHistory();

          Hologram.restorePageState(
            {
              componentRegistryEntries: ComponentRegistry.entries,
              instanceId: App.instanceId,
              pageModule: receiptsPageModule,
              pageParams: Type.map(),
              requestedPage: null,
              scrollPosition: null,
              subscriptionReceipts: [],
            },
            null,
          );

          Hologram.mountWhenReady(true);

          assert.isFalse(Hologram.isServedStateMounted);
          sinon.assert.notCalled(bindStub);
        });
      });
    });

    describe("the server exception an error page is shown for", () => {
      const overlay = () =>
        document.getElementById("hologram-server-error-overlay");

      const overlayText = () => overlay().lastChild.textContent;

      const serverError = [
        [{text: "** (RuntimeError) my message", tone: "banner"}],
      ];

      // Modules of each test's own: the mount registers them, and a page whose module is registered
      // doesn't wait for its bundle.
      const pagePayload = (name, fields = {}) => ({
        ...payloadFor(`server-error-${testCount}-${name}`),
        identityPeriod: IdentityTracker.period,
        pageModule: serialized(
          Type.atom(
            `Elixir.Hologram.Test.Fixtures.ServerError${testCount}.${name}`,
          ),
        ),
        ...fields,
      });

      const errorPagePayload = (fields = {}) =>
        pagePayload("ErrorPage", {serverError: serverError, ...fields});

      const runFrame = () => {
        const callbacks = frames;
        frames = [];
        callbacks.forEach((callback) => callback());
      };

      const announceBundle = (payload) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: payload.pageDigest},
        ];

        ScriptRegistry.defineLoaded({});
        MountGate.settle();
      };

      const showPage = async (payload) => {
        await Navigation.loadNewPage("/target", payload);
        runFrame();
      };

      const mountPage = async (payload) => {
        await showPage(payload);
        announceBundle(payload);
        runFrame();
      };

      let assetPathEntries,
        frames,
        instanceId,
        originalHistoryId,
        originalPagePath,
        renderStub;

      let testCount = 0;

      beforeEach(() => {
        IdentityTracker.init("tag-1");

        testCount += 1;

        assetPathEntries = AssetPathRegistry.entries;
        frames = [];
        instanceId = App.instanceId;
        originalHistoryId = BackForward.historyId;
        originalPagePath = BackForward.pagePath;

        globalThis.Hologram.assetManifest = {};
        globalThis.Hologram.config.errorOverlay = true;
        window.requestAnimationFrame = (callback) => frames.push(callback);

        renderStub = sinon.stub(PageRender, "render");
        sinon.stub(window, "scrollTo");
        sinon.stub(Sse, "start");
        seedCurrentPage();
      });

      afterEach(() => {
        ServerErrorOverlay.hide();

        renderStub.restore();
        window.scrollTo.restore();
        Sse.start.restore();

        delete window.requestAnimationFrame;
        delete globalThis.Hologram.assetManifest;
        globalThis.Hologram.config.errorOverlay = false;

        clearIdentityTracker();
        App.instanceId = instanceId;
        AssetPathRegistry.entries = assetPathEntries;
        BackForward.historyId = originalHistoryId;
        PageUser.identityPeriod = null;
        BackForward.pagePath = originalPagePath;
        PageRender.virtualDocument = null;
        LiveReload.pageBundleDigests.clear();
        removeBundleScripts();
        sessionStorage.clear();
        ComponentRegistry.clear();

        // The mount data of a page that never mounted, which the next test's mount would read.
        MountData.drop();
      });

      // A live reload of the page reloads the tab while the page loads, and not once it is on
      // screen (see LiveReload.handleReload()).
      it("leaves no page loading once the page mounts", async () => {
        const payload = errorPagePayload();

        await showPage(payload);

        assert.isNotNull(PageTransition.loadingPageModule);

        announceBundle(payload);

        assert.isNull(PageTransition.loadingPageModule);
      });

      it("names the page loading when the tab holds its code", async () => {
        const payload = errorPagePayload();

        await mountPage(payload);

        const requestSpy = sinon.spy(LiveReload, "recordPageBundleRequest");

        try {
          // The chunk it waits for keeps the mount from running at once.
          await Navigation.loadNewPage(
            "/target",
            errorPagePayload({chunks: ["held-chunk"]}),
          );

          runFrame();

          // The page's bundle isn't asked for again.
          sinon.assert.notCalled(requestSpy);
        } finally {
          requestSpy.restore();
        }

        assert.deepStrictEqual(
          PageTransition.loadingPageModule,
          Deserializer.deserialize(payload.pageModule),
        );
      });

      it("is shown over the error page once its first render is done", async () => {
        const payload = errorPagePayload();

        renderStub.callsFake(() => assert.isNull(overlay()));

        await showPage(payload);
        announceBundle(payload);

        assert.isNull(overlay());

        runFrame();

        sinon.assert.calledOnce(renderStub);
        assert.equal(overlayText(), "** (RuntimeError) my message");
      });

      it("is shown when the error page's first render raises", async () => {
        const payload = errorPagePayload();

        renderStub.throws(new Error("my render error"));

        await showPage(payload);
        announceBundle(payload);

        assert.throws(() => runFrame(), Error, "my render error");
        assert.equal(overlayText(), "** (RuntimeError) my message");
      });

      it("is not shown when the overlay is disabled", async () => {
        globalThis.Hologram.config.errorOverlay = false;

        await mountPage(errorPagePayload());

        assert.isNull(overlay());
      });

      it("is not shown over a page that came with none", async () => {
        await mountPage(pagePayload("Page"));

        assert.isNull(overlay());
      });

      it("gives way to the one the next error page is shown for", async () => {
        await mountPage(errorPagePayload());

        await mountPage(
          errorPagePayload({
            serverError: [
              [{text: "** (RuntimeError) my other message", tone: "banner"}],
            ],
          }),
        );

        assert.equal(overlayText(), "** (RuntimeError) my other message");
      });

      // The overlay stops the body from scrolling while it is up, and the destination's patch can
      // set the body's style.
      it("is taken down before the next page is patched in", async () => {
        await mountPage(errorPagePayload());
        assert.isNotNull(overlay());

        const patchStub = sinon
          .stub(Vdom, "patchVirtualDocument")
          .callsFake((virtualDocument) => {
            assert.isNull(overlay());
            return virtualDocument;
          });

        try {
          await showPage(pagePayload("Page"));

          sinon.assert.calledOnce(patchStub);
          assert.isNull(overlay());
        } finally {
          patchStub.restore();
        }
      });

      it("is taken down by Back, and not shown again by a restored error page", async () => {
        await mountPage(pagePayload("Page"));
        const pageHistoryId = BackForward.historyId;

        await mountPage(errorPagePayload());
        const errorPageHistoryId = BackForward.historyId;

        assert.isNotNull(overlay());

        renderStub.callsFake(() => assert.isNull(overlay()));

        await BackForward.handlePopstateEvent({state: pageHistoryId});
        runFrame();

        assert.isNull(overlay());

        await BackForward.handlePopstateEvent({state: errorPageHistoryId});
        runFrame();

        sinon.assert.callCount(renderStub, 4);
        assert.isNull(overlay());
      });

      it("is dropped when Back leaves the error page before it mounts", async () => {
        await mountPage(pagePayload("Page"));
        const pageHistoryId = BackForward.historyId;

        await showPage(errorPagePayload());
        await BackForward.handlePopstateEvent({state: pageHistoryId});
        runFrame();

        assert.isNull(overlay());
      });

      it("is not shown over a page that took the error page's place before its first render", async () => {
        const payload = errorPagePayload();

        await showPage(payload);

        // The next page's frame is asked for before the error page's mount asks for its own, so it
        // comes first.
        await Navigation.loadNewPage("/next", pagePayload("UnmountedPage"));
        announceBundle(payload);
        runFrame();

        assert.isNull(overlay());
      });
    });
  });

  describe("handleBeforeunloadEvent()", () => {
    let executeActionStub, saveStub, savePageSnapshotStub;

    const actionSpecDom = Type.keywordList([
      [Type.atom("text"), Type.bitstring("my_action")],
    ]);

    beforeEach(() => {
      ActionQueue.entries = [];
      EtsStorage.isRestored = true;

      executeActionStub = sinon.stub(ActionRunner, "execute");
      saveStub = sinon.stub(EtsStorage, "save");
      savePageSnapshotStub = sinon.stub(BackForward, "savePageSnapshot");

      const event = new window.MouseEvent("click");
      ClickHold.hold(event, {}, 0);
      UiEvents.handle(event, "click_outside", actionSpecDom, cid1)();
    });

    afterEach(() => {
      ClickHold.release();
      ActionQueue.entries = [];
      EtsStorage.isRestored = false;
      sinon.restore();
    });

    it("runs the actions held for a click before it saves the page", () => {
      sinon.assert.notCalled(executeActionStub);

      Hologram.handleBeforeunloadEvent();

      sinon.assert.calledOnce(executeActionStub);
      sinon.assert.calledOnceWithExactly(savePageSnapshotStub, true);
      sinon.assert.calledOnce(saveStub);

      sinon.assert.callOrder(executeActionStub, savePageSnapshotStub, saveStub);
    });

    it("saves the page and the ETS tables when a held action raises", () => {
      executeActionStub.throws(new Error("action failed"));

      assert.throws(
        () => Hologram.handleBeforeunloadEvent(),
        Error,
        "action failed",
      );

      sinon.assert.calledOnceWithExactly(savePageSnapshotStub, true);
      sinon.assert.calledOnce(saveStub);
    });
  });

  describe("handlePageshowEvent()", () => {
    let calls;

    beforeEach(() => {
      calls = {
        check: sinon.stub(PageUser, "checkIdentity").resolves(),
        connect: sinon.stub(Client, "connect"),
        isConnected: sinon.stub(Client, "isConnected").returns(true),
        resumeBroadcast: sinon.stub(IdentityBroadcast, "resume"),
        resumeStream: sinon.stub(Sse, "resume"),
      };
    });

    afterEach(() => {
      Object.values(calls).forEach((stub) => stub.restore());
    });

    // A login another tab posts must be either heard or in the cookie the two requests carry.
    it("opens the identity channel before it asks who is logged in and reopens the stream", () => {
      Hologram.handlePageshowEvent({persisted: true});

      sinon.assert.calledOnce(calls.resumeBroadcast);
      sinon.assert.callOrder(calls.resumeBroadcast, calls.check);
      sinon.assert.callOrder(calls.resumeBroadcast, calls.resumeStream);
      sinon.assert.calledOnceWithExactly(calls.connect, true);
    });

    it("leaves a connected page that was not in the cache as it is", () => {
      Hologram.handlePageshowEvent({persisted: false});

      sinon.assert.notCalled(calls.resumeBroadcast);
      sinon.assert.notCalled(calls.check);
      sinon.assert.notCalled(calls.resumeStream);
      sinon.assert.notCalled(calls.connect);
    });
  });

  describe("mountDocument()", () => {
    let mountStub;

    beforeEach(() => {
      mountStub = sinon.stub(MountGate, "mountWhenReady");
    });

    afterEach(() => {
      mountStub.restore();
      MountGate.require([]);
      MountGate.cancel();
    });

    // A page whose point is lost on the way still mounts, its rows giving way to the stored ones,
    // so only a test notices it gone.
    it("mounts the first page with the point its render read at", async () => {
      const serialized = (term) =>
        JSON.parse(Serializer.serialize(term, "server"));

      const pageModule = Type.atom("Elixir.Hologram.Test.Fixtures.FirstPage");

      const block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";

      block.textContent = JSON.stringify({
        actorEntityId: null,
        actorKey: null,
        componentRegistry: serialized(Type.map()),
        pageDigest: "first-page",
        pageModule: serialized(pageModule),
        pageParams: serialized(Type.map()),
        selfEchoes: serialized(Type.list()),
        subReceiptAdds: serialized(Type.list()),
        subReceiptDrops: serialized(Type.list()),
        syncCountTypes: {},
        syncCounts: {},
        syncLogSeq: "9007199254740995",
        syncPoint: "9007199254740993",
        syncPolicyDigest: "p0",
        syncRebuildSeq: 3,
        syncRows: {},
        syncTokensDigest: "digest-1",
      });

      document.body.appendChild(block);
      BootData.read();

      // Stopped right after the ingest, before the page is registered for the tests after.
      const ingestMountData = sinon.stub().throws(new Error("mount failed"));

      Hologram.dataLayer = {
        actorKeyChanges: () => 0,
        ingestMountData,
        reconnectIfFollowed: sinon.spy(),
      };

      try {
        Hologram.mountDocument();

        const mount = mountStub.firstCall.args[0];

        // A snapshot an earlier test restored leaves one mount reading no mount data, used up by
        // this first try when it's there.
        assert.throws(mount);

        if (ingestMountData.notCalled) {
          assert.throws(mount, "mount failed");
        }

        sinon.assert.calledOnceWithMatch(ingestMountData, {
          pageModule,
          syncLogSeq: "9007199254740995",
          syncPoint: "9007199254740993",
          syncPolicyDigest: "p0",
          syncRebuildSeq: 3,
          syncTokensDigest: "digest-1",
        });
      } finally {
        Hologram.isMounting = false;
        Hologram.dataLayer = null;
        block.remove();
        BootData.read();
        ComponentRegistry.clear();
        LiveReload.pageBundleDigests.delete(pageModule.value);
      }
    });
  });

  describe("run()", () => {
    const errorPageModule = Type.atom(
      "Elixir.Hologram.Test.Fixtures.DocumentErrorPage",
    );

    const errorPageParams = Type.map([
      [Type.atom("status"), Type.integer(500)],
    ]);

    const requestedPage = {
      pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.RaisingPage"),
      pageParams: Type.map(),
    };

    const serialized = (term) =>
      JSON.parse(Serializer.serialize(term, "server"));

    const bootData = {
      assetManifest: {},
      chunks: [],
      componentRegistry: serialized(Type.map()),
      csrfToken: "my_csrf_token",
      identityTag: "1.tag-1",
      instanceId: "my_instance_id",
      pageDigest: "document-error-page",
      pageModule: serialized(errorPageModule),
      pageParams: serialized(errorPageParams),
      requestedPage: {
        pageModule: serialized(requestedPage.pageModule),
        pageParams: serialized(requestedPage.pageParams),
      },
      selfEchoes: serialized(Type.list()),
      serverError: [[{text: "** (RuntimeError) my message", tone: "banner"}]],
      subReceiptAdds: serialized(Type.list()),
      subReceiptDrops: serialized(Type.list()),
      userSeal: "seal-1",
    };

    const globalFieldNames = [
      "assetManifest",
      "csrfToken",
      "dispatchAction",
      "identityTag",
      "initialChunkDigests",
      "initialPageDigest",
      "instanceId",
      "pageUserSeal",
      "userSeal",
    ];

    const overlay = () =>
      document.getElementById("hologram-server-error-overlay");

    let assetPathEntries,
      block,
      consoleInspect,
      originalGlobalFields,
      originalHistoryId,
      originalInstanceId,
      originalPagePath,
      sandbox;

    // The document starts once, and a later run() only mounts its page again, from the boot data
    // read here.
    const runDocument = async () => {
      IdentityTracker.init(bootData.identityTag, bootData.userSeal);
      ScriptRegistry.defineLoaded({});
      BootData.read();
      Hologram.run();
      await waitForEventLoop();
    };

    beforeEach(() => {
      assetPathEntries = AssetPathRegistry.entries;
      consoleInspect = console.inspect;
      originalHistoryId = BackForward.historyId;
      originalInstanceId = App.instanceId;
      originalPagePath = BackForward.pagePath;

      originalGlobalFields = Object.fromEntries(
        globalFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      // The start of a document listens on the window and the document, connects and defines the
      // ported functions for good, none of which is to reach the other tests.
      sandbox = sinon.createSandbox();
      sandbox.stub(window, "addEventListener");
      sandbox.stub(document, "addEventListener");
      sandbox.stub(window, "scrollTo");
      sandbox.stub(Client, "connect");
      sandbox.stub(PageCode, "defineDataModel").resolves();
      sandbox.stub(Interpreter, "defineManuallyPortedFunction");
      sandbox.stub(Sse, "start");
      sandbox.stub(BackForward, "isBackForwardLoad").returns(true);
      sandbox.stub(PageRender, "render");

      window.requestAnimationFrame = (callback) => callback();

      globalThis.Hologram.config.errorOverlay = true;
      globalThis.Hologram._pendingJsInteropActions = [];

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "document-error-page"},
      ];

      block = document.createElement("script");
      block.type = "application/json";
      block.id = "hologram-boot-data";
      block.textContent = JSON.stringify(bootData);
      document.body.appendChild(block);
    });

    afterEach(() => {
      ServerErrorOverlay.hide();
      sandbox.restore();
      block.remove();

      // With no block left, a read holds no boot data, so none leaks into a later test.
      BootData.read();

      for (const name of globalFieldNames) {
        globalThis.Hologram[name] = originalGlobalFields[name];
      }

      delete window.requestAnimationFrame;
      delete globalThis.Hologram._pendingJsInteropActions;
      globalThis.Hologram.config.errorOverlay = false;

      console.inspect = consoleInspect;
      clearIdentityTracker();
      history.replaceState(null, null);
      sessionStorage.clear();
      App.instanceId = originalInstanceId;
      AssetPathRegistry.entries = assetPathEntries;
      ComponentRegistry.clear();
      BootState.state = "pending";
      BootState.waiters = [];
      PageEpochs.domEpoch = 0;
      BackForward.historyId = originalHistoryId;
      Hologram.isMounting = false;
      Hologram.isServedStateMounted = false;
      PageUser.identityPeriod = null;
      BackForward.pagePath = originalPagePath;
      PageEpochs.registryEpoch = 0;
      LiveReload.pageBundleDigests.clear();
      MountGate.require([]);
      MountGate.cancel();
      ScriptRegistry.statuses.clear();
      ScriptRegistry.waiters = [];
    });

    // The start rethrows what raised in it, which reaches no handler, so it is caught here, or
    // the test run would end.
    const runDocumentRaising = async () => {
      const unhandledRejections = [];
      const onUnhandledRejection = (reason) => unhandledRejections.push(reason);

      process.on("unhandledRejection", onUnhandledRejection);

      try {
        await runDocument();
        await waitForEventLoop();
      } finally {
        process.off("unhandledRejection", onUnhandledRejection);
      }

      return unhandledRejections;
    };

    // The browser went back to the document's entry, and the requested page raised again for it.
    // The error page is restored from its snapshot, which holds no exception, so what is shown is
    // the one the document came with. A document's snapshot is found only when it starts, so this
    // is also where a restored page is checked not to count as mounted with the served state.
    it("shows the document's server exception over an error page restored from its snapshot, mounted with other state than the served one", async () => {
      history.replaceState("history-document-error-page", null);

      sessionStorage.setItem(
        snapshotKeyOf("history-document-error-page"),
        Serializer.serialize(
          {
            chunkDigests: [],
            componentRegistryEntries: Type.map(),
            identityPeriod: "ended-period",
            identityTag: "1.tag-1",
            instanceId: "restored-instance",
            pageDigest: "document-error-page",
            pageModule: errorPageModule,
            pageParams: errorPageParams,
            requestedPage: requestedPage,
            runtimeDigest: null,
            scrollPosition: [0, 0],
            subscriptionReceipts: [],
            url: ownUrl(),
          },
          "client",
        ),
      );

      Hologram.isServedStateMounted = true;

      await runDocument();

      assert.equal(App.instanceId, "restored-instance");
      assert.isFalse(Hologram.isServedStateMounted);
      assert.equal(
        overlay().lastChild.textContent,
        "** (RuntimeError) my message",
      );
    });

    it("shows the document's server exception over its error page", async () => {
      await runDocument();

      assert.equal(
        overlay().lastChild.textContent,
        "** (RuntimeError) my message",
      );
    });

    it("records that the page mounted with the state the document was served with", async () => {
      await runDocument();

      assert.isTrue(Hologram.isServedStateMounted);
    });

    // Its commands carry the seal, which the server answers a refusal by the CSRF check by.
    it("mounts the page acting for the user the document was rendered for", async () => {
      await runDocument();

      assert.equal(globalThis.Hologram.pageUserSeal, "seal-1");
    });

    // A popstate waits for the start to settle (see BackForward.handlePopstateEvent()).
    it("fails the start when its setup raises", async () => {
      const error = new Error("my setup error");
      sandbox.stub(ScriptRegistry, "whenLoaded").throws(error);
      const waiter = sinon.spy();
      BootState.waiters = [waiter];

      const unhandledRejections = await runDocumentRaising();

      assert.equal(BootState.state, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
      assert.include(unhandledRejections, error);
    });

    it("fails the start when its mount raises", async () => {
      const error = new Error("my mount error");
      sandbox.stub(ActionScheduler, "queueServerInits").throws(error);
      const waiter = sinon.spy();
      BootState.waiters = [waiter];

      const unhandledRejections = await runDocumentRaising();

      assert.equal(BootState.state, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
      assert.include(unhandledRejections, error);
    });

    it("fails the start when one of the document's own scripts fails", async () => {
      globalThis.Hologram.pendingScripts = [];
      const waiter = sinon.spy();
      BootState.waiters = [waiter];

      // What the start requires when the document starts, which happens once per file.
      MountGate.require(["document-error-page"]);

      await runDocument();

      sinon.assert.notCalled(waiter);

      // Raised only when the document starts in this test, which takes the script's path then.
      errorsRaisedLater(() => ScriptRegistry.markFailed("document-error-page"));
      await waitForEventLoop();

      assert.equal(BootState.state, "failed");
      sinon.assert.calledOnceWithExactly(waiter, "failed");
    });
  });
});
