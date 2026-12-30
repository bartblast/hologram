"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  errorsRaisedLater,
  encodedSubscriptionReceiptKey,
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

import ActionLock from "../../assets/js/action_lock.mjs";
import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import AwaitedReplies from "../../assets/js/awaited_replies.mjs";
import AwaitingActions from "../../assets/js/awaiting_actions.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import BootData from "../../assets/js/boot_data.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import EtsStorage from "../../assets/js/ets_storage.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountData from "../../assets/js/mount_data.mjs";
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
import PendingActions from "../../assets/js/pending_actions.mjs";
import Renderer from "../../assets/js/renderer.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";
import Sse from "../../assets/js/sse.mjs";
import Type from "../../assets/js/type.mjs";
import Vdom from "../../assets/js/vdom.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

describe("PageMount", () => {
  let originalComponentsEpoch,
    originalCount,
    originalHistoryId,
    originalPagePath,
    originalState,
    originalUrl,
    showNoticeStub;

  // The page a test starts with stands under the address bar's URL. The runtime sets the failure
  // handler when the document starts, which no test here does.
  beforeEach(() => {
    originalComponentsEpoch = PageEpochs.componentsEpoch;
    originalCount = Navigation.count;
    originalHistoryId = BackForward.historyId;
    originalPagePath = BackForward.pagePath;
    originalState = history.state;
    originalUrl = window.location.href;

    BackForward.isPageAtLocation = true;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = true;
    BackForward.pageUrl = ownUrl();

    ScriptRegistry.failureHandler = (digest, path, isFetchFailure) =>
      PageCode.handleScriptFailure(digest, path, isFetchFailure);

    // The real one leaves a timer behind, and many tests have a mount raise.
    showNoticeStub = sinon.stub(PageFailureNotice, "show");
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    showNoticeStub.restore();
    history.replaceState(originalState, "", originalUrl);

    BackForward.historyId = originalHistoryId;
    BackForward.isPageAtLocation = false;
    BackForward.isPopstateComing = false;
    BackForward.isSessionSnapshotMoveStarted = false;
    BackForward.pagePath = originalPagePath;
    BackForward.pageUrl = null;
    BackForward.restoreEpoch = null;

    Navigation.count = originalCount;
    PageEpochs.componentsEpoch = originalComponentsEpoch;

    PageCodeRetry.reset();
    ScriptRegistry.failureHandler = null;
    ScriptRegistry.paths.clear();
  });

  // A navigation that fails records its epoch dead for the rest of the session, and every later
  // dispatch stamped with that epoch is dropped. Left in place, a test's failed navigation would
  // decide the outcome of whichever test reuses the epoch next.
  afterEach(() => PageEpochs.deadEpochs.clear());

  // Some pages a test shows are never mounted, so what their mount would have taken in is dropped
  // here, with the page's markup.
  afterEach(() => {
    PageTransition.end();
    PageTransition.endArrival();

    PageMount.isServedStateMounted = false;
    LiveReload.requestedPageDigests = new Map();
    MountData.drop();
    PageCode.chunkDigests.clear();

    document.body.replaceChildren();
  });

  registerPageLoadHooks();

  describe("mountDocument()", () => {
    let mountStub, originalInitialPageDigest;

    beforeEach(() => {
      originalInitialPageDigest = globalThis.Hologram.initialPageDigest;
      mountStub = sinon.stub(MountGate, "mountWhenReady");
    });

    afterEach(() => {
      globalThis.Hologram.initialPageDigest = originalInitialPageDigest;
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
        PageMount.mountDocument();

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
        PageMount.isMounting = false;
        Hologram.dataLayer = null;
        block.remove();
        BootData.read();
        ComponentRegistry.clear();
        LiveReload.pageBundleDigests.delete(pageModule.value);
      }
    });
  });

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
        "instanceToken",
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

        PageMount.mountDocument();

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
          PageMount.isMounting = false;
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

      it("goes on with the claim of the page that waits", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await showPage("stale-13", {claimedSubReceipts: claim});

          IdentityTracker.observe("2.tag-2");
          bundleArrives("stale-13");

          const [, , {previousClaim}] = fetchPageStub.firstCall.args;

          assert.strictEqual(previousClaim, claim);
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      // An error page is shown at the requested page's address, and the user who signed in may get
      // that page.
      it("asks for the requested page when the one that waits is an error page", async () => {
        await showPage("stale-12", {
          requestedPage: {
            pageModule: serialized(
              Type.alias("Hologram.Test.Fixtures.DeniedPage"),
            ),
            pageParams: serialized(
              Type.map([[Type.atom("id"), Type.integer(7)]]),
            ),
          },
        });

        IdentityTracker.observe("2.tag-2");
        bundleArrives("stale-12");

        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      // The visitor asked for another page meanwhile, which takes over from this one's.
      it("leaves the page asked for meanwhile to its own request", async () => {
        await showPage("stale-7");

        const loading = sinon.stub(Navigation, "loadNewPage");

        try {
          IdentityTracker.observe("2.tag-2");
          bundleArrives("stale-7");

          sinon.assert.calledOnce(fetchPageStub);
          const answer = fetchPageStub.lastCall.args[0];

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
          instanceToken: "restored-instance-token",
          pageDigest: pageDigest,
          pageModule: snapshotModule,
          pageParams: Type.map(),
          scrollPosition: scrollPosition,
          subscriptionReceipts: [],
          url: ownUrl(),
        });

        let digestStub, instanceId, instanceToken, restoring;

        // The restore waits for the page's bundle, which restoredBundleArrives() brings.
        const restore = async (historyId, digest, scrollPosition = [0, 0]) => {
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
          instanceToken = App.instanceToken;
          digestStub = sinon.stub(Client, "fetchPageDigest");
          dataLayer.saved = sinon.stub().resolves(null);
        });

        afterEach(() => {
          digestStub.restore();
          sessionStorage.clear();
          App.instanceId = instanceId;
          App.instanceToken = instanceToken;
          document.head
            .querySelectorAll('script[src*="RestoredPage"]')
            .forEach((script) => script.remove());
        });

        it("takes the page as rendered for the previous user when none rendered since the move", async () => {
          const mark = sinon.stub(ComponentRegistry, "markForPreviousUser");
          const mountWhenReady = sinon.stub(PageMount, "mountWhenReady");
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
          const mountWhenReady = sinon.stub(PageMount, "mountWhenReady");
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

          assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());

          sinon.assert.notCalled(dataLayer.restore);
          sinon.assert.notCalled(reloadStub);
        });

        // Both pages hold a "page" component, so the cid alone doesn't tell them apart.
        it("drops a broadcast that arrives while the page's bundle loads, and keeps one that arrives once the page is restored", async () => {
          const executeAction = sinon.stub(ActionRunner, "execute");
          const mountWhenReady = sinon.stub(PageMount, "mountWhenReady");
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
                pendingEntry: PendingActions.list(PageEpochs.registryEpoch)[0],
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
            PageMount.isMounting = false;
          }

          assert.strictEqual(error?.message, "mount failed");
          sinon.assert.calledOnce(dataLayer.mountRestoredPage);
        });

        // A page that never got to mount left its data behind.
        it("doesn't go on with the claim of a page it took over from", async () => {
          const claim = App.subscriptionReceiptRegistry.claim();

          try {
            await showPage("abandoned-1", {claimedSubReceipts: claim});
            await restore("history-snapshot-2", "restored-2");

            IdentityTracker.observe("2.tag-2");
            await restoredBundleArrives("restored-2");

            sinon.assert.calledOnce(fetchPageStub);

            const [, , {previousClaim}] = fetchPageStub.firstCall.args;

            assert.isNull(previousClaim);
          } finally {
            App.subscriptionReceiptRegistry.releaseClaims();
          }
        });

        // The page that answers is the one left next, and is saved where it was scrolled to.
        it("doesn't take the position of the restore it gave up on for the page that answers", async () => {
          await restore("history-snapshot-4", "restored-4", [0, 640]);

          IdentityTracker.observe("2.tag-2");
          await restoredBundleArrives("restored-4");

          await fetchPageStub.firstCall.args[0]({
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
            // A page whose mount raised isn't saved.
            PageMount.hasFailed = false;
            PageMount.isMounting = false;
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

          await fetchPageStub.firstCall.args[0]({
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
            PageMount.isMounting = false;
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
          PageMount.isMounting = false;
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
    const droppedReceipt = receipt("dropped", Type.bitstring("token-dropped"));
    const lateReceipt = receipt("late", Type.bitstring("token-late"));
    const addedReceipt = receipt("added", Type.bitstring("token-added"));
    const grantedReceipt = receipt("granted", Type.bitstring("token-granted"));
    const revokedReceipt = receipt("revoked", Type.bitstring("token-revoked"));
    const regrantedReceipt = receipt(
      "regranted",
      Type.bitstring("token-regranted"),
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
          receipt("regranted", Type.bitstring("token-claimed")),
          staleReceipt,
        ]),
        Type.list(),
      );

      const claimedSubReceipts = App.subscriptionReceiptRegistry.claim();

      // What a late reply of the page left did meanwhile: an add, and a drop of a receipt the
      // page mounted now keeps.
      App.subscriptionReceiptRegistry.merge(
        Type.list([lateReceipt]),
        Type.list([Type.tuple([Type.atom("kept"), Type.bitstring("layout")])]),
      );

      // What the live connection sent meanwhile: a grant, a drop and a refresh.
      App.subscriptionReceiptRegistry.mergeStreamed(
        Type.list([grantedReceipt, freshReceipt]),
        Type.list([
          Type.tuple([Type.atom("revoked"), Type.bitstring("layout")]),
        ]),
      );

      // A grant of a key the page drops, which its answer was worked out before.
      App.subscriptionReceiptRegistry.mergeStreamed(
        Type.list([regrantedReceipt]),
        Type.list(),
        7,
      );

      await mountPage(
        receiptsPagePayload({
          claimedSubReceipts: claimedSubReceipts,
          subReceiptAdds: serialized(Type.list([addedReceipt])),
          subReceiptDrops: serialized(
            Type.list([
              Type.tuple([Type.atom("dropped"), Type.bitstring("layout")]),
              Type.tuple([Type.atom("regranted"), Type.bitstring("layout")]),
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
      assert.isFalse(App.subscriptionReceiptRegistry.entries.has(key("late")));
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

    it("hold a receipt the page drops that the live connection granted after the request", () => {
      assert.deepStrictEqual(
        App.subscriptionReceiptRegistry.entries.get(key("regranted")),
        regrantedReceipt,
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
          key("regranted"),
        ]);
      });

      // The page's answer can have been worked out before the subscription was removed.
      it("is done by the mount of a page that adds a receipt the live connection dropped after the request", async () => {
        const claimedSubReceipts = App.subscriptionReceiptRegistry.claim();

        App.subscriptionReceiptRegistry.mergeStreamed(
          Type.list(),
          Type.list([
            Type.tuple([Type.atom("late"), Type.bitstring("layout")]),
          ]),
        );

        await mountNextPage({claimedSubReceipts});

        sinon.assert.calledOnce(bindStub);
        sinon.assert.calledWithExactly(bindStub, epochs.registry);
        assert.include(boundKeys, key("late"));
      });

      // Its request has bound them.
      it("isn't done by the mount of a page a navigation fetched", async () => {
        await mountNextPage();

        assert.isTrue(App.subscriptionReceiptRegistry.entries.has(key("late")));

        sinon.assert.notCalled(bindStub);
      });

      it("isn't done by the mount of a restored page", async () => {
        await mountNextPage({isPrefetched: true});
        bindStub.resetHistory();

        PageMount.restorePageState(
          {
            componentRegistryEntries: ComponentRegistry.entries,
            instanceId: App.instanceId,
            instanceToken: App.instanceToken,
            pageModule: receiptsPageModule,
            pageParams: Type.map(),
            requestedPage: null,
            scrollPosition: null,
            subscriptionReceipts: [],
          },
          null,
        );

        PageMount.mountWhenReady(true);

        assert.isFalse(PageMount.isServedStateMounted);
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
      instanceToken,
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
      instanceToken = App.instanceToken;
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
      App.instanceToken = instanceToken;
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

  describe("a page whose mount or first render raises", () => {
    let assetPathEntries,
      frames,
      instanceId,
      instanceToken,
      reloadStub,
      sandbox;

    let testCount = 0;

    // Modules of each test's own: the mount registers them, and a page whose module is registered
    // doesn't wait for its bundle.
    const pagePayload = (name) => ({
      ...payloadFor(`raising-${testCount}-${name}`),
      identityPeriod: IdentityTracker.period,
      pageModule: serialized(
        Type.atom(`Elixir.Hologram.Test.Fixtures.Raising${testCount}.${name}`),
      ),
    });

    const runFrame = () => frames.splice(0).forEach((frame) => frame());

    // Up to the frame of the first render.
    const mountPage = async (name) => {
      const payload = pagePayload(name);

      await Navigation.loadNewPage("/target", payload);
      runFrame();

      ScriptRegistry.statuses.set(payload.pageDigest, "loaded");
      MountGate.settle();

      return BackForward.historyId;
    };

    // Two pages, with the first one's history id.
    const visitTwoPages = async () => {
      const historyId = await mountPage("PageA");
      runFrame();
      await mountPage("PageB");
      runFrame();

      return historyId;
    };

    const errorOf = async (promise) => {
      try {
        await promise;
      } catch (error) {
        return error;
      }

      return null;
    };

    beforeEach(() => {
      IdentityTracker.init("tag-1");
      sandbox = sinon.createSandbox();

      testCount += 1;

      assetPathEntries = AssetPathRegistry.entries;
      frames = [];
      instanceId = App.instanceId;
      instanceToken = App.instanceToken;

      globalThis.Hologram.assetManifest = {};
      window.requestAnimationFrame = (callback) => frames.push(callback);

      reloadStub = sandbox.stub(BrowserLocation, "reload");
      sandbox.stub(PageRender, "render");
      sandbox.stub(window, "scrollTo");
      sandbox.stub(Sse, "start");
      seedCurrentPage();
    });

    afterEach(() => {
      sandbox.restore();

      delete window.requestAnimationFrame;
      delete globalThis.Hologram.assetManifest;

      clearIdentityTracker();
      App.instanceId = instanceId;
      App.instanceToken = instanceToken;
      AssetPathRegistry.entries = assetPathEntries;
      LiveReload.pageBundleDigests.clear();
      PageFailureNotice.reset();
      PageRender.virtualDocument = null;
      PageUser.identityPeriod = null;
      removeBundleScripts();
      sessionStorage.clear();
      ComponentRegistry.clear();
    });

    it("shows the notice when the mount raises", async () => {
      sandbox
        .stub(ActionScheduler, "queueServerInits")
        .throws(new Error("my mount error"));

      const error = await errorOf(mountPage("PageA"));

      assert.equal(error?.message, "my mount error");
      sinon.assert.called(showNoticeStub);
      sinon.assert.notCalled(reloadStub);
    });

    it("shows the notice when the first render raises", async () => {
      PageRender.render.throws(new Error("my render error"));

      await mountPage("PageA");

      sinon.assert.notCalled(showNoticeStub);
      assert.throws(() => runFrame(), "my render error");
      sinon.assert.called(showNoticeStub);

      await waitForEventLoop();
      sinon.assert.notCalled(reloadStub);
    });

    it("takes the notice down once a later render finishes", async () => {
      const notice = () =>
        document.getElementById("hologram-page-failure-notice");

      showNoticeStub.restore();
      sandbox.useFakeTimers({toFake: ["setTimeout"]});

      PageRender.render.throws(new Error("my render error"));

      await mountPage("PageA");
      assert.throws(() => runFrame(), "my render error");
      assert.isNotNull(notice());

      const pageRender = {sel: "html", data: {}, children: []};

      PageRender.render.restore();
      sandbox.stub(Renderer, "renderPage").returns(pageRender);
      sandbox.stub(Vdom, "patchVirtualDocument").returns(pageRender);
      PageRender.render();

      assert.isNull(notice());
    });

    // The notice would speak of the page on screen, which is another one by then.
    it("shows no notice when a later page came before the first render raised", async () => {
      PageRender.render.throws(new Error("my render error"));

      await mountPage("PageA");
      await Navigation.loadNewPage("/next", pagePayload("PageB"));
      const [renderPageA, showPageB] = frames.splice(0);

      showPageB();
      assert.throws(() => renderPageA(), "my render error");

      sinon.assert.notCalled(showNoticeStub);
    });

    it("reloads the entry when a restored page's mount raises", async () => {
      const historyId = await visitTwoPages();

      sandbox
        .stub(ActionScheduler, "queuePendingActions")
        .throws(new Error("my mount error"));

      const error = await errorOf(
        BackForward.handlePopstateEvent({state: historyId}),
      );

      await waitForEventLoop();

      assert.equal(error?.message, "my mount error");
      sinon.assert.called(showNoticeStub);
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.calledOnce(reloadStub);
    });

    it("reloads the entry when a restored page's first render raises", async () => {
      const historyId = await visitTwoPages();

      PageRender.render.throws(new Error("my render error"));

      await BackForward.handlePopstateEvent({state: historyId});
      assert.throws(() => runFrame(), "my render error");
      await waitForEventLoop();

      sinon.assert.called(showNoticeStub);
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.calledOnce(reloadStub);
    });

    // The entry's page stays given up until the browser loads it, so a jump to a #fragment meanwhile
    // can't leave it on screen.
    it("reloads the entry when the browser moves between #fragments before the reload", async () => {
      const historyId = await visitTwoPages();
      let endSave;

      PageRender.render.throws(new Error("my render error"));

      await BackForward.handlePopstateEvent({state: historyId});

      Hologram.dataLayer = {
        reconnectIfFollowed: () => null,
        saved: () =>
          new Promise((resolve) => {
            endSave = resolve;
          }),
      };

      assert.throws(() => runFrame(), "my render error");

      Hologram.dataLayer = null;

      await BackForward.handlePopstateEvent({state: null});
      endSave();
      await waitForEventLoop();

      sinon.assert.calledOnce(reloadStub);
    });

    it("gives the page up and reloads nothing when a later navigation began before a restored page's mount raised", async () => {
      const historyId = await visitTwoPages();

      sandbox.stub(ActionScheduler, "queuePendingActions").callsFake(() => {
        Navigation.begin();
        throw new Error("my mount error");
      });

      const error = await errorOf(
        BackForward.handlePopstateEvent({state: historyId}),
      );

      await waitForEventLoop();

      assert.equal(error?.message, "my mount error");
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.called(showNoticeStub);
      sinon.assert.notCalled(reloadStub);
    });

    it("gives the page up and reloads nothing when a later navigation began before a restored page's first render raised", async () => {
      const historyId = await visitTwoPages();

      PageRender.render.throws(new Error("my render error"));

      await BackForward.handlePopstateEvent({state: historyId});
      Navigation.begin();
      assert.throws(() => runFrame(), "my render error");
      await waitForEventLoop();

      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.called(showNoticeStub);
      sinon.assert.notCalled(reloadStub);
    });

    // Forward would show what the page left half in place as a working page.
    describe("isn't saved when it's left", () => {
      const snapshotOf = (historyId) =>
        PageSnapshots.get(historyId, BackForward.entryUrl());

      // Leaves the failed page with Back, and checks the next page that mounts is saved again.
      const assertOnlyNextPageSaved = async (previousHistoryId) => {
        const failedHistoryId = BackForward.historyId;

        await BackForward.handlePopstateEvent({state: previousHistoryId});
        runFrame();

        assert.notEqual(failedHistoryId, previousHistoryId);
        assert.isNull(await snapshotOf(failedHistoryId));

        const nextHistoryId = await mountPage("PageC");
        runFrame();
        await BackForward.handlePopstateEvent({state: previousHistoryId});

        assert.isNotNull(await snapshotOf(nextHistoryId));
      };

      it("after its mount raised", async () => {
        const historyId = await mountPage("PageA");
        runFrame();

        const queueServerInitsStub = sandbox
          .stub(ActionScheduler, "queueServerInits")
          .throws(new Error("my mount error"));

        const error = await errorOf(mountPage("PageB"));
        queueServerInitsStub.restore();

        assert.equal(error?.message, "my mount error");
        await assertOnlyNextPageSaved(historyId);
      });

      it("after its first render raised", async () => {
        const historyId = await mountPage("PageA");
        runFrame();

        await mountPage("PageB");
        PageRender.render.throws(new Error("my render error"));
        assert.throws(() => runFrame(), "my render error");
        PageRender.render.resetBehavior();

        await assertOnlyNextPageSaved(historyId);
      });
    });

    // Like on boot data that can't be decoded.
    it("drops the actions dispatched before and after a mount that raised before any page was set", async () => {
      const mountedPage = MountedPage.state();
      const executeStub = sandbox.stub(ActionRunner, "execute");
      const warnStub = sandbox.stub(console, "warn");

      sandbox.stub(MountData, "take").throws(new Error("my boot data error"));

      MountedPage.set({
        pageModule: null,
        pageParams: null,
        requestedPage: null,
      });
      PageRender.virtualDocument = null;

      try {
        ActionScheduler.dispatch("early_action", "page");
        assert.lengthOf(ActionScheduler.pendingJsInteropActions, 1);

        assert.throws(
          () => PageMount.mountWhenReady(false),
          "my boot data error",
        );

        assert.deepStrictEqual(ActionScheduler.pendingJsInteropActions, []);
        sinon.assert.calledOnce(warnStub);
        assert.include(warnStub.firstCall.args.join(" "), "early_action");

        ActionScheduler.dispatch("later_action", "page");
        await waitForEventLoop();

        sinon.assert.calledTwice(warnStub);
        assert.include(warnStub.secondCall.args.join(" "), "later_action");
        sinon.assert.notCalled(executeStub);
        sinon.assert.notCalled(reloadStub);
      } finally {
        ActionScheduler.dropPendingJsInterop();
        MountedPage.set(mountedPage);
      }
    });

    // The markup of the page left is still up then, and a click on it carries the restored page's
    // epoch.
    it("drops an action of a restored page whose first render raised after a later navigation began", async () => {
      const historyId = await visitTwoPages();
      const executeStub = sandbox.stub(ActionRunner, "execute");
      const warnStub = sandbox.stub(console, "warn");

      PageRender.render.throws(new Error("my render error"));

      await BackForward.handlePopstateEvent({state: historyId});
      Navigation.begin();
      assert.throws(() => runFrame(), "my render error");

      ActionScheduler.dispatch("my_action", "page", {});
      await waitForEventLoop();

      sinon.assert.notCalled(executeStub);
      sinon.assert.calledOnceWithMatch(
        warnStub,
        "dropped an action dispatched on a page that has been left",
      );
    });

    // A document the browser loaded for Back or Forward would otherwise load over and over.
    it("reloads nothing when a page restored on a document load raises", async () => {
      await mountPage("PageA");
      runFrame();

      PageRender.virtualDocument = null;
      MountData.holdRestored([0, 0]);

      // The boot render keeps the server's render before it's done.
      PageRender.render.callsFake(() => {
        PageRender.virtualDocument = {sel: "html", data: {}, children: []};
        throw new Error("my render error");
      });

      PageMount.mountWhenReady(true);
      assert.throws(() => runFrame(), "my render error");
      await waitForEventLoop();

      sinon.assert.called(showNoticeStub);
      sinon.assert.notCalled(reloadStub);
    });
  });

  describe("the actions a page waits for", () => {
    // Modules of each test's own: the mount registers them, and a page whose module is registered
    // doesn't wait for its bundle.
    const pagePayload = (name) => ({
      ...payloadFor(`pending-actions-${testCount}-${name}`),
      identityPeriod: IdentityTracker.period,
      pageModule: serialized(
        Type.atom(
          `Elixir.Hologram.Test.Fixtures.PendingActions${testCount}.${name}`,
        ),
      ),
    });

    const runFrame = () => {
      const callbacks = frames;
      frames = [];
      callbacks.forEach((callback) => callback());
    };

    // All the pages stand under one URL, since nothing moves the address bar back in a test. The
    // page being left has been saved before the frame, and goes on running until it.
    const mountPage = async (
      name,
      {beforeFrame = () => null, beforeMount = () => null} = {},
    ) => {
      const payload = pagePayload(name);

      await Navigation.loadNewPage("/target", payload);
      await beforeFrame();
      runFrame();
      beforeMount();

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: payload.pageDigest},
      ];

      ScriptRegistry.defineLoaded({});
      MountGate.settle();
      runFrame();

      return BackForward.historyId;
    };

    // The restored page's first render waits for the next frame.
    const goTo = (historyId) =>
      BackForward.handlePopstateEvent({state: historyId});

    const goToAndRender = async (historyId) => {
      await goTo(historyId);
      runFrame();
    };

    const actionNamed = (name, delay = 0) =>
      Type.actionStruct({
        name: Type.atom(name),
        params: Type.map(),
        target: Type.bitstring("page"),
        delay: Type.integer(delay),
      });

    const schedule = (name, delay) =>
      ActionScheduler.schedule(actionNamed(name, delay));

    // The tests have no OPFS, so the snapshots are stored in session storage.
    const storedSnapshot = (historyId) =>
      Deserializer.deserialize(
        sessionStorage.getItem(snapshotKeyOf(historyId)),
      );

    const storedActions = (historyId) =>
      storedSnapshot(historyId).pendingActions;

    const storedAwaitingActions = (historyId) =>
      storedSnapshot(historyId).awaitingActions;

    const storedActionNames = (historyId) =>
      storedActions(historyId).map((entry) => nameOf(entry.action));

    // Puts the tab in a document that has nothing of the earlier one but what it stored: a period of
    // its own under the same identity, and the entry's snapshot as read back from storage.
    const startAnotherDocument = async (
      historyId,
      changeSnapshot = () => null,
    ) => {
      const snapshot = storedSnapshot(historyId);
      changeSnapshot(snapshot);

      // The earlier document's timers went with it.
      const now = clock.now;
      clock.reset();
      clock.setSystemTime(now);

      IdentityTracker.init("tag-1");
      PageUser.identityPeriod = IdentityTracker.period;
      await PageSnapshots.put(historyId, snapshot.url, snapshot, true);
    };

    const hidePage = () => {
      const listenStub = sinon.stub(window, "addEventListener");
      BackForward.listenForPagehide();
      const handlePagehide = listenStub.firstCall.args[1];
      listenStub.restore();

      handlePagehide();
    };

    const announceChunk = async (digest) => {
      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: digest},
      ];

      ScriptRegistry.defineLoaded({});
      await clock.tickAsync(0);
    };

    const chunkScripts = () =>
      Array.from(
        document.head.querySelectorAll("script[src^='/hologram/chunk-']"),
      );

    // Leaves the tab with none of the chunks, as another document starts.
    const forgetChunks = () => {
      PageCode.chunkDigests = new Set();

      ["LATE0001", "LATE0002"].forEach((digest) =>
        ScriptRegistry.statuses.delete(digest),
      );

      chunkScripts().forEach((script) => script.remove());
    };

    // The names of the actions that ran, each with the page it ran on.
    let ran;

    let assetPathEntries,
      chunkDigests,
      clock,
      executeStub,
      frames,
      instanceId,
      instanceToken,
      originalHistoryId,
      originalPagePath,
      warnStub;

    let testCount = 0;

    const nameOf = (action) =>
      Erlang_Maps["get/2"](Type.atom("name"), action).value;

    const pageName = () => MountedPage.module().value.split(".").at(-1);

    beforeEach(() => {
      IdentityTracker.init("tag-1");

      testCount += 1;

      assetPathEntries = AssetPathRegistry.entries;
      chunkDigests = PageCode.chunkDigests;
      frames = [];
      instanceId = App.instanceId;
      instanceToken = App.instanceToken;
      originalHistoryId = BackForward.historyId;
      originalPagePath = BackForward.pagePath;
      ran = [];

      globalThis.Hologram.assetManifest = {};
      PageCode.chunkDigests = new Set();
      window.requestAnimationFrame = (callback) => frames.push(callback);

      clock = sinon.useFakeTimers({
        now: 1_000_000,
        toFake: ["Date", "clearTimeout", "setTimeout"],
      });

      executeStub = sinon.stub(ActionRunner, "execute").callsFake((action) => {
        ran.push(`${nameOf(action)} on ${pageName()}`);
      });

      warnStub = sinon.stub(console, "warn");
      sinon.stub(PageRender, "render");
      sinon.stub(window, "scrollTo");
      sinon.stub(Sse, "start");
      seedCurrentPage();
    });

    afterEach(() => {
      clock.restore();
      executeStub.restore();
      warnStub.restore();
      PageRender.render.restore();
      window.scrollTo.restore();
      Sse.start.restore();

      delete window.requestAnimationFrame;
      delete globalThis.Hologram.assetManifest;

      forgetChunks();
      clearIdentityTracker();
      App.instanceId = instanceId;
      App.instanceToken = instanceToken;
      AssetPathRegistry.entries = assetPathEntries;
      BackForward.historyId = originalHistoryId;
      BackForward.pagePath = originalPagePath;
      PageCode.chunkDigests = chunkDigests;
      PageUser.identityPeriod = null;
      PageRender.virtualDocument = null;
      LiveReload.pageBundleDigests.clear();
      removeBundleScripts();
      sessionStorage.clear();
      ComponentRegistry.clear();
      MountData.drop();
    });

    it("run on time when the page stays", async () => {
      await mountPage("PageA");
      schedule("my_action", 100);

      clock.tick(99);
      assert.deepStrictEqual(ran, []);

      clock.tick(1);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);
    });

    it("never run on the page the visitor went to", async () => {
      await mountPage("PageA");
      schedule("my_action", 100);
      await mountPage("PageB");

      clock.tick(1000);

      assert.deepStrictEqual(ran, []);
      assert.deepStrictEqual(ActionQueue.entries, []);
      sinon.assert.notCalled(warnStub);
    });

    it("run after what was left of their delay when Back comes before it ran out", async () => {
      const historyId = await mountPage("PageA");
      schedule("my_action", 100);
      clock.tick(30);
      await mountPage("PageB");
      clock.tick(30);

      await goToAndRender(historyId);

      clock.tick(39);
      assert.deepStrictEqual(ran, []);

      clock.tick(1);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);

      clock.tick(1000);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);
    });

    it("run after the restored page's first render when Back comes after their delay ran out", async () => {
      const historyId = await mountPage("PageA");
      schedule("my_action", 100);
      await mountPage("PageB");
      clock.tick(1000);

      await goTo(historyId);
      assert.deepStrictEqual(ran, []);

      runFrame();
      assert.deepStrictEqual(ran, ["my_action on PageA"]);

      clock.tick(1000);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);
      sinon.assert.notCalled(warnStub);
    });

    it("run once when the page is restored twice", async () => {
      const historyId = await mountPage("PageA");
      schedule("my_action", 100);
      const otherHistoryId = await mountPage("PageB");

      await goToAndRender(historyId);
      await goToAndRender(otherHistoryId);
      clock.tick(1000);
      assert.deepStrictEqual(ran, []);

      await goToAndRender(historyId);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);

      await goToAndRender(otherHistoryId);
      await goToAndRender(historyId);
      clock.tick(1000);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);
    });

    it("are kept when the restored page is left before its first render", async () => {
      const historyId = await mountPage("PageA");
      schedule("my_action", 100);
      const otherHistoryId = await mountPage("PageB");
      clock.tick(1000);

      // The action is on the queue, waiting for the first render.
      await goTo(historyId);
      assert.equal(ActionQueue.entries.length, 1);

      await goToAndRender(otherHistoryId);
      assert.deepStrictEqual(ran, []);
      assert.deepStrictEqual(ActionQueue.entries, []);

      await goToAndRender(historyId);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);
      sinon.assert.notCalled(warnStub);
    });

    it("are kept when their delay ran out while another action held the component", async () => {
      const historyId = await mountPage("PageA");

      let settle;

      executeStub.onFirstCall().returns(
        new Promise((resolve) => {
          settle = resolve;
        }),
      );

      ActionScheduler.enqueue(actionNamed("awaiting_action"));
      schedule("my_action", 100);
      clock.tick(100);
      assert.equal(ActionQueue.entries.length, 1);

      await mountPage("PageB");
      settle();
      await clock.tickAsync(0);
      assert.deepStrictEqual(ran, []);

      await goToAndRender(historyId);
      assert.deepStrictEqual(ran, ["my_action on PageA"]);
      sinon.assert.notCalled(warnStub);
    });

    // The restore is decided on, so the registry's epoch is already the next page's, while the
    // registry still holds the left page.
    it("are saved with a page that is left while a restore waits for its page", async () => {
      const historyId = await mountPage("PageA");
      schedule("my_action", 100);
      PageEpochs.beginInRegistry();
      await BackForward.savePageSnapshot();

      const saveStub = sinon.stub(BackForward, "savePageSnapshot").resolves();

      try {
        await mountPage("PageB");
      } finally {
        saveStub.restore();
      }

      clock.tick(1000);
      await goToAndRender(historyId);

      assert.deepStrictEqual(ran, ["my_action on PageA"]);
    });

    it("run in the order they were due when several delays ran out", async () => {
      const historyId = await mountPage("PageA");
      schedule("third_action", 300);
      schedule("first_action", 100);
      schedule("second_action", 200);
      schedule("later_action", 5000);
      await mountPage("PageB");
      clock.tick(1000);

      await goToAndRender(historyId);

      assert.deepStrictEqual(ran, [
        "first_action on PageA",
        "second_action on PageA",
        "third_action on PageA",
      ]);

      clock.tick(4000);
      assert.equal(ran.at(-1), "later_action on PageA");
    });

    it("stay marked as pushed by the server", async () => {
      const historyId = await mountPage("PageA");

      ActionScheduler.schedule(
        actionNamed("my_action", 100),
        PageEpochs.registryEpoch,
        PageUser.actorKeyChanges(),
        true,
      );

      await mountPage("PageB");
      clock.tick(1000);
      await goTo(historyId);

      assert.deepStrictEqual(
        ActionQueue.entries.map((entry) => entry.isPushed),
        [true],
      );
    });

    // The snapshot is saved a frame before the page is left, and its actions still run meanwhile.
    it("don't run again when they ran between the save and the moment the page was left", async () => {
      const historyId = await mountPage("PageA");
      schedule("my_action", 100);
      await BackForward.savePageSnapshot();

      const saveStub = sinon.stub(BackForward, "savePageSnapshot").resolves();

      try {
        clock.tick(100);
        assert.deepStrictEqual(ran, ["my_action on PageA"]);

        await mountPage("PageB");
      } finally {
        saveStub.restore();
      }

      await goToAndRender(historyId);
      clock.tick(1000);

      assert.deepStrictEqual(ran, ["my_action on PageA"]);
    });

    it("are dropped with a warning when the logged-in user changed since", async () => {
      const historyId = await mountPage("PageA");
      schedule("overdue_action", 100);
      schedule("later_action", 5000);
      await mountPage("PageB");
      clock.tick(1000);

      const changes = PageUser.actorKeyChanges();

      const changesStub = sinon
        .stub(PageUser, "actorKeyChanges")
        .returns(changes + 1);

      try {
        await goToAndRender(historyId);
        clock.tick(10_000);
      } finally {
        changesStub.restore();
      }

      assert.deepStrictEqual(ran, []);

      assert.deepStrictEqual(
        warnStub.getCalls().map((call) => call.args),
        [":overdue_action", ":later_action"].map((name) => [
          "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
          name,
        ]),
      );
    });

    // An action of the page's own script, dispatched while the page's code loaded, before the mount
    // took up the page's user.
    it("run when their own page's mount changed the logged-in user after they were scheduled", async () => {
      const changes = PageUser.actorKeyChanges();
      const changesStub = sinon.stub(PageUser, "actorKeyChanges");
      changesStub.returns(changes);

      try {
        const historyId = await mountPage("PageA", {
          beforeMount: () => {
            ActionScheduler.schedule(
              actionNamed("my_action", 100),
              PageEpochs.domEpoch,
            );

            changesStub.returns(changes + 1);
          },
        });

        await mountPage("PageB");
        clock.tick(1000);
        await goToAndRender(historyId);
      } finally {
        changesStub.restore();
      }

      assert.deepStrictEqual(ran, ["my_action on PageA"]);
      sinon.assert.notCalled(warnStub);
    });

    it("leave the page's snapshot when the logged-in user changed since", async () => {
      const historyId = await mountPage("PageA");
      schedule("old_action", 100);

      const changes = PageUser.actorKeyChanges();

      const changesStub = sinon
        .stub(PageUser, "actorKeyChanges")
        .returns(changes + 1);

      try {
        schedule("new_action", 100);
        await BackForward.savePageSnapshot();
      } finally {
        changesStub.restore();
      }

      assert.deepStrictEqual(storedActionNames(historyId), ["new_action"]);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
        ":old_action",
      );
    });

    describe("in another document", () => {
      it("run from the page's stored snapshot", async () => {
        const historyId = await mountPage("PageA");
        schedule("later_action", 5000);
        schedule("overdue_action", 100);
        await mountPage("PageB");

        await startAnotherDocument(historyId);
        clock.tick(1000);
        await goTo(historyId);
        assert.deepStrictEqual(ran, []);

        runFrame();
        assert.deepStrictEqual(ran, ["overdue_action on PageA"]);

        clock.tick(3999);
        assert.deepStrictEqual(ran, ["overdue_action on PageA"]);

        clock.tick(1);

        assert.deepStrictEqual(ran, [
          "overdue_action on PageA",
          "later_action on PageA",
        ]);

        clock.tick(10_000);
        assert.equal(ran.length, 2);
        sinon.assert.notCalled(warnStub);
      });

      it("take that document's count of changes of the logged-in user", async () => {
        const changesStub = sinon.stub(PageUser, "actorKeyChanges").returns(5);

        try {
          const historyId = await mountPage("PageA");
          schedule("my_action", 100);
          await mountPage("PageB");

          assert.deepStrictEqual(
            storedActions(historyId).map((entry) => entry.actorKeyChanges),
            [5],
          );

          await startAnotherDocument(historyId);
          changesStub.returns(0);
          clock.tick(1000);
          await goToAndRender(historyId);
        } finally {
          changesStub.restore();
        }

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        sinon.assert.notCalled(warnStub);
      });

      it("wait no longer than their own delay when the clock went back", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);
        await mountPage("PageB");

        await startAnotherDocument(historyId);
        clock.setSystemTime(500_000);
        await goToAndRender(historyId);

        clock.tick(99);
        assert.deepStrictEqual(ran, []);

        clock.tick(1);
        assert.deepStrictEqual(ran, ["my_action on PageA"]);
      });

      it("are none when the snapshot was taken before snapshots saved them", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);
        await mountPage("PageB");

        await startAnotherDocument(historyId, (snapshot) => {
          delete snapshot.pendingActions;
        });

        clock.tick(1000);
        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        assert.deepStrictEqual(ran, []);

        assert.deepStrictEqual(
          PendingActions.list(PageEpochs.registryEpoch),
          [],
        );
      });
    });

    // The page goes on running between its save and the moment it's left.
    describe("are stored as they are when the page is left", () => {
      let etsSaveStub;

      beforeEach(() => {
        etsSaveStub = sinon.stub(EtsStorage, "save");
        EtsStorage.isRestored = true;
      });

      afterEach(() => {
        etsSaveStub.restore();
        EtsStorage.isRestored = false;
        BackForward.untaggedEntriesMayBeStale = false;
      });

      it("for a page of a navigation", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);
        await Navigation.loadNewPage("/target", pagePayload("PageB"));
        assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

        clock.tick(100);
        schedule("next_action", 100);
        runFrame();
        await clock.tickAsync(0);

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        assert.deepStrictEqual(storedActionNames(historyId), ["next_action"]);
      });

      it("for Back", async () => {
        const otherHistoryId = await mountPage("PageA");
        const historyId = await mountPage("PageB");
        schedule("my_action", 100);

        const get = PageSnapshots.get;

        const getStub = sinon
          .stub(PageSnapshots, "get")
          .callsFake((...args) => {
            assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);
            clock.tick(100);

            return get(...args);
          });

        try {
          await goTo(otherHistoryId);
          await clock.tickAsync(0);
        } finally {
          getStub.restore();
        }

        assert.deepStrictEqual(ran, ["my_action on PageB"]);
        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      // The browser can scroll to the position of the entry it went to while the snapshot is read.
      it("for Back, with the scroll position the page was left at", async () => {
        const otherHistoryId = await mountPage("PageA");
        const historyId = await mountPage("PageB");
        schedule("my_action", 100);

        const scrollY = window.scrollY;
        window.scrollY = 2000;

        const get = PageSnapshots.get;

        const getStub = sinon
          .stub(PageSnapshots, "get")
          .callsFake((...args) => {
            window.scrollY = 0;
            clock.tick(100);

            return get(...args);
          });

        try {
          await goTo(otherHistoryId);
          await clock.tickAsync(0);
        } finally {
          getStub.restore();
          window.scrollY = scrollY;
        }

        assert.deepStrictEqual(storedActionNames(historyId), []);
        assert.equal(storedSnapshot(historyId).scrollPosition[1], 2000);
      });

      it("for a page left through a document load", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);

        BackForward.savePageSnapshot(true);
        clock.tick(100);
        hidePage();

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        assert.deepStrictEqual(storedActionNames(historyId), []);
        sinon.assert.calledOnce(etsSaveStub);
      });

      // Some browsers don't fire beforeunload, which saves the page.
      it("for a restored page left through a document load with no save before", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);
        await mountPage("PageB");

        await startAnotherDocument(historyId);
        clock.tick(1000);
        await goToAndRender(historyId);
        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

        hidePage();

        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      it("for a page restored in the same document and left through a document load with no save before", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);
        await mountPage("PageB");

        clock.tick(1000);
        await goToAndRender(historyId);
        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

        hidePage();

        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      it("for a page reloaded and left through a document load with no save before", async () => {
        const historyId = await mountPage("PageA");
        schedule("my_action", 100);
        await mountPage("PageB");
        assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

        // The reload keeps the entry's id, and its page starts afresh.
        await mountPage("PageA");
        BackForward.historyId = historyId;
        schedule("my_action", 100);
        clock.tick(100);
        assert.deepStrictEqual(ran, ["my_action on PageA"]);

        hidePage();

        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      it("with no second save for a document load when none ran or was scheduled meanwhile", async () => {
        await mountPage("PageA");
        schedule("my_action", 100);
        BackForward.savePageSnapshot(true);

        const saveSpy = sinon.spy(BackForward, "savePageSnapshot");

        try {
          hidePage();
          sinon.assert.notCalled(saveSpy);
        } finally {
          saveSpy.restore();
        }

        sinon.assert.notCalled(etsSaveStub);
      });

      it("with no second save when none ran or was scheduled meanwhile", async () => {
        await mountPage("PageA");
        schedule("my_action", 100);
        await Navigation.loadNewPage("/target", pagePayload("PageB"));

        const saveSpy = sinon.spy(BackForward, "savePageSnapshot");

        try {
          runFrame();
          sinon.assert.notCalled(saveSpy);
        } finally {
          saveSpy.restore();
        }
      });
    });

    describe("from the server, once their page has been left", () => {
      const leftWarning = (name) => [
        "Hologram: dropped an action dispatched on a page that has been left:",
        name,
      ];

      const userChangedWarning = (name) => [
        "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
        name,
      ];

      const warnings = () => warnStub.getCalls().map((call) => call.args);

      // The action of a command's reply carries the page the command was sent from.
      const push = (name, epoch, {chunkDigests = [], delay = 0} = {}) =>
        ActionScheduler.schedulePushed(
          actionNamed(name, delay),
          chunkDigests,
          epoch,
        );

      it("run when they come after Back", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");
        await goToAndRender(historyId);

        push("my_action", epoch);
        clock.tick(0);

        assert.deepStrictEqual(ran, ["my_action on PageA"]);

        clock.tick(1000);
        assert.equal(ran.length, 1);
        sinon.assert.notCalled(warnStub);
      });

      it("run after Back when they come while the page is away", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");

        push("my_action", epoch);
        clock.tick(1000);
        assert.deepStrictEqual(ran, []);

        await goToAndRender(historyId);
        clock.tick(1000);

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        sinon.assert.notCalled(warnStub);
      });

      it("run once their delay, counted from when they came, has run out", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");
        clock.tick(1000);

        push("my_action", epoch, {delay: 100});
        clock.tick(30);
        await goToAndRender(historyId);

        clock.tick(69);
        assert.deepStrictEqual(ran, []);

        clock.tick(1);
        assert.deepStrictEqual(ran, ["my_action on PageA"]);
      });

      it("run after Back when their chunks load while the page is away", async () => {
        const historyId = await mountPage("PageA");
        push("my_action", undefined, {chunkDigests: ["LATE0001"]});
        await mountPage("PageB");

        await announceChunk("LATE0001");
        assert.deepStrictEqual(ran, []);
        assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

        await goToAndRender(historyId);

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        sinon.assert.notCalled(warnStub);
      });

      it("run when their chunks load after Back", async () => {
        const historyId = await mountPage("PageA");
        push("my_action", undefined, {chunkDigests: ["LATE0001"]});
        await mountPage("PageB");
        await goToAndRender(historyId);
        assert.deepStrictEqual(ran, []);

        await announceChunk("LATE0001");

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
      });

      it("run in another document, which finds their chunks listed", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");
        assert.deepStrictEqual(storedSnapshot(historyId).chunkDigests, []);

        // The page's state can have come to need a chunk no action named.
        PageCode.requestChunks(["LATE0002"]);
        await announceChunk("LATE0002");

        push("my_action", epoch, {chunkDigests: ["LATE0001"]});
        await announceChunk("LATE0001");

        assert.sameMembers(storedSnapshot(historyId).chunkDigests, [
          "LATE0001",
          "LATE0002",
        ]);

        await startAnotherDocument(historyId);
        forgetChunks();

        const going = goTo(historyId);
        await clock.tickAsync(0);
        assert.equal(chunkScripts().length, 2);

        await announceChunk("LATE0001");
        await announceChunk("LATE0002");
        await going;
        runFrame();

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
      });

      it("run on their own page when they come while a restore waits for its chunks", async () => {
        PageCode.requestChunks(["LATE0001"]);
        await announceChunk("LATE0001");

        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        const otherHistoryId = await mountPage("PageB");
        const otherEpoch = PageEpochs.registryEpoch;
        forgetChunks();

        const going = goTo(historyId);
        await clock.tickAsync(0);
        assert.equal(pageName(), "PageB");

        push("restored_page_action", epoch);
        push("left_page_action", otherEpoch);
        clock.tick(0);
        assert.deepStrictEqual(ran, []);

        await announceChunk("LATE0001");
        await going;
        runFrame();
        clock.tick(1000);
        assert.deepStrictEqual(ran, ["restored_page_action on PageA"]);

        await goToAndRender(otherHistoryId);
        clock.tick(1000);

        assert.deepStrictEqual(ran, [
          "restored_page_action on PageA",
          "left_page_action on PageB",
        ]);

        sinon.assert.notCalled(warnStub);
      });

      // Until the next page mounts, a broadcast finds its target among the left page's components.
      it("run after Back when they come before the next page's mount", async () => {
        const historyId = await mountPage("PageA");
        await mountPage("PageB", {beforeMount: () => push("my_action")});
        clock.tick(1000);
        assert.deepStrictEqual(ran, []);

        await goToAndRender(historyId);

        assert.deepStrictEqual(ran, ["my_action on PageA"]);
        sinon.assert.notCalled(warnStub);
      });

      it("are dropped with a warning, and not stored, when live reload rebuilt the page since", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        const pageModule = MountedPage.module();
        await mountPage("PageB");

        const config = globalThis.Hologram.config;
        globalThis.Hologram.config = {...config, liveReload: true};

        try {
          LiveReload.handleReload([pageModule.value], MountedPage.module());
          assert.isTrue(LiveReload.releasedPages.has(pageModule.value));

          push("my_action", epoch);
        } finally {
          globalThis.Hologram.config = config;
          LiveReload.releasedPages.delete(pageModule.value);
        }

        clock.tick(0);

        assert.deepStrictEqual(ran, []);
        assert.deepStrictEqual(warnings(), [leftWarning(":my_action")]);
        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      // Back asks for the requested page again there, rather than restore the error page.
      it("are dropped with a warning, and not stored, when the page is an error page where live reload runs", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");

        const [snapshot] = PageSnapshots.holding(PendingActions.list(epoch));
        snapshot.requestedPage = {module: MountedPage.module()};

        const config = globalThis.Hologram.config;
        globalThis.Hologram.config = {...config, liveReload: true};

        try {
          push("my_action", epoch);
        } finally {
          globalThis.Hologram.config = config;
        }

        clock.tick(0);

        assert.deepStrictEqual(ran, []);
        assert.deepStrictEqual(warnings(), [leftWarning(":my_action")]);
        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      it("are stored under every URL the page was saved under", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await BackForward.savePageSnapshot();

        const snapshot = PageSnapshots.holding(PendingActions.list(epoch))[0];
        const otherSnapshot = {...snapshot, url: "/target?tab=2"};
        await PageSnapshots.put(historyId, otherSnapshot.url, otherSnapshot);
        await mountPage("PageB");

        push("my_action", epoch);
        await clock.tickAsync(0);

        const otherStored = Deserializer.deserialize(
          sessionStorage.getItem(
            PageSnapshots.key(historyId, otherSnapshot.url),
          ),
        );

        assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

        assert.deepStrictEqual(
          otherStored.pendingActions.map((entry) => nameOf(entry.action)),
          ["my_action"],
        );
      });

      it("are dropped with a warning when the page was left with no snapshot", async () => {
        await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;

        const saveStub = sinon.stub(BackForward, "savePageSnapshot").resolves();

        try {
          await mountPage("PageB");
        } finally {
          saveStub.restore();
        }

        push("my_action", epoch);
        clock.tick(0);

        assert.deepStrictEqual(ran, []);
        assert.deepStrictEqual(warnings(), [leftWarning(":my_action")]);
      });

      it("are dropped with a warning when the logged-in user changed while their chunks loaded", async () => {
        const historyId = await mountPage("PageA");
        push("my_action", undefined, {chunkDigests: ["LATE0001"]});
        await mountPage("PageB");

        const changes = PageUser.actorKeyChanges();

        const changesStub = sinon
          .stub(PageUser, "actorKeyChanges")
          .returns(changes + 1);

        try {
          await announceChunk("LATE0001");
        } finally {
          changesStub.restore();
        }

        assert.deepStrictEqual(warnings(), [userChangedWarning(":my_action")]);
        assert.deepStrictEqual(storedActionNames(historyId), []);
      });

      it("are dropped with a warning, and not stored, when the page's identity has ended", async () => {
        const historyId = await mountPage("PageA");
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");
        IdentityTracker.init("tag-2");

        push("my_action", epoch);
        clock.tick(0);

        assert.deepStrictEqual(ran, []);
        assert.deepStrictEqual(warnings(), [leftWarning(":my_action")]);
        assert.deepStrictEqual(storedActionNames(historyId), []);
      });
    });

    // The page was left before it finished loading, so nothing saved it.
    it("are dropped with a warning when their page was left with no snapshot", async () => {
      await mountPage("PageA");
      schedule("my_action", 100);
      const epoch = PageEpochs.registryEpoch;

      const saveStub = sinon.stub(BackForward, "savePageSnapshot").resolves();

      try {
        await mountPage("PageB");
      } finally {
        saveStub.restore();
      }

      sinon.assert.notCalled(warnStub);
      clock.tick(100);

      assert.deepStrictEqual(ran, []);
      assert.deepStrictEqual(PendingActions.list(epoch), []);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action dispatched on a page that has been left:",
        ":my_action",
      );
    });

    // A click on the left page's markup, which stays up until the restored page's first render.
    it("leave out an action of a page that has already been left", async () => {
      const historyId = await mountPage("PageA");
      await mountPage("PageB");
      const leftEpoch = PageEpochs.domEpoch;

      await goTo(historyId);
      ActionScheduler.schedule(actionNamed("my_action", 100), leftEpoch);
      runFrame();
      clock.tick(1000);

      assert.deepStrictEqual(ran, []);

      sinon.assert.calledOnceWithExactly(
        warnStub,
        "Hologram: dropped an action dispatched on a page that has been left:",
        ":my_action",
      );
    });

    // The actions run for real here, with the bodies a test gives them. What isn't an action goes
    // through.
    describe("that were awaiting when it was left", () => {
      const page = Type.bitstring("page");

      const stateWith = (written) =>
        Type.map([[Type.atom("written"), Type.atom(written)]]);

      const resultWith = (written, next = {}) =>
        Type.componentStruct({...next, state: stateWith(written)});

      const stateOf = (componentStruct) =>
        Erlang_Maps["get/2"](Type.atom("state"), componentStruct);

      const pageState = () =>
        stateOf(ComponentRegistry.getComponentStruct(page));

      // Starts an action that awaits until it's settled, on the page on screen. It stops the way
      // Task.await/1 does, so that other actions can run meanwhile. The count of changes of the
      // logged-in user is the one it's dispatched under.
      const startAwaiting = async (
        actorKeyChanges = PageUser.actorKeyChanges(),
      ) => {
        const settling = {};

        const promise = new Promise((resolve, reject) => {
          settling.resolve = resolve;
          settling.reject = reject;
        });

        bodies.awaiting_action = () => ActionLock.suspend(promise);

        ActionQueue.enqueue(
          actionNamed("awaiting_action"),
          PageEpochs.registryEpoch,
          actorKeyChanges,
        );

        ActionRunner.run();
        await clock.tickAsync(0);

        return {
          reject: async (error) => {
            settling.reject(error);
            await clock.tickAsync(0);
          },
          resolve: async (result) => {
            settling.resolve(result);
            await clock.tickAsync(0);
          },
        };
      };

      // An action that records the state it got.
      const recordState = (name) => {
        bodies[name] = (componentStruct) => {
          seenStates.push(stateOf(componentStruct));
          return resultWith(name);
        };
      };

      let bodies, goToStub, rejections, seenStates, sendCommandStub;

      beforeEach(() => {
        bodies = {};
        rejections = [];
        seenStates = [];

        const callNamedFunctionStub = sinon
          .stub(Interpreter, "callNamedFunction")
          .callsFake((module, fun, args, context) => {
            if (fun.value !== "action") {
              return callNamedFunctionStub.wrappedMethod(
                module,
                fun,
                args,
                context,
              );
            }

            const [name, _params, componentStruct] = args.data;

            ran.push(`${name.value} on ${pageName()}`);

            return bodies[name.value](componentStruct);
          });

        // The rejection of an action goes on to the "unhandledrejection" listener, which would fail
        // the test here.
        executeStub.callsFake((...args) => {
          const result = executeStub.wrappedMethod(...args);

          if (result instanceof Promise) {
            result.finally = (callback) =>
              Promise.prototype.finally
                .call(result, callback)
                .catch((error) => rejections.push(error.message));
          }

          return result;
        });

        goToStub = sinon.stub(Navigation, "goTo");
        sendCommandStub = sinon.stub(Client, "sendCommand");
        sinon.stub(Renderer, "refreshDerived");
      });

      afterEach(() => {
        goToStub.restore();
        sendCommandStub.restore();
        Interpreter.callNamedFunction.restore();
        Renderer.refreshDerived.restore();
        BackForward.untaggedEntriesMayBeStale = false;

        // The ones a test expects it takes out itself.
        assert.deepStrictEqual(rejections, []);
      });

      it("land their result when they settle after Back", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        await goToAndRender(historyId);

        PageRender.render.resetHistory();
        await action.resolve(resultWith("late"));

        assert.deepStrictEqual(pageState(), stateWith("late"));
        assert.deepStrictEqual(ran, ["awaiting_action on PageA"]);

        assert.deepStrictEqual(
          AwaitingActions.list(PageEpochs.registryEpoch),
          [],
        );

        sinon.assert.calledOnce(PageRender.render);
        sinon.assert.notCalled(warnStub);
      });

      it("land their result after the restored page's first render when they settle before Back", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        const otherState = pageState();

        await action.resolve(resultWith("late"));
        assert.strictEqual(pageState(), otherState);

        await goTo(historyId);
        assert.notDeepEqual(pageState(), stateWith("late"));

        PageRender.render.resetHistory();
        runFrame();

        assert.deepStrictEqual(pageState(), stateWith("late"));
        sinon.assert.calledTwice(PageRender.render);
        sinon.assert.notCalled(warnStub);
      });

      it("land their result after the first render when they settle between the restore and that render", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        await goTo(historyId);

        await action.resolve(resultWith("late"));
        assert.notDeepEqual(pageState(), stateWith("late"));

        runFrame();
        assert.deepStrictEqual(pageState(), stateWith("late"));
      });

      it("keep their result when the page is left again before it lands", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        const otherHistoryId = await mountPage("PageB");
        const otherState = pageState();

        await goTo(historyId);
        await action.resolve(resultWith("late"));

        await goToAndRender(otherHistoryId);
        assert.deepStrictEqual(pageState(), otherState);

        await goToAndRender(historyId);
        assert.deepStrictEqual(pageState(), stateWith("late"));
        sinon.assert.notCalled(warnStub);
      });

      it("land their result once", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        const otherHistoryId = await mountPage("PageB");

        await action.resolve(
          resultWith("late", {
            nextCommand: Type.commandStruct({
              name: Type.atom("my_command"),
              params: Type.map(),
            }),
          }),
        );

        await goToAndRender(historyId);
        await goToAndRender(otherHistoryId);
        await goToAndRender(historyId);

        sinon.assert.calledOnce(sendCommandStub);
      });

      it("log the time they took until they settled, without the time their page was away", async () => {
        const nowStub = sinon.stub(performance, "now").returns(1000);
        const logStub = sinon.stub(console, "log");

        try {
          const historyId = await mountPage("PageA");
          const action = await startAwaiting();
          await mountPage("PageB");

          nowStub.returns(4000);
          await action.resolve(resultWith("late"));

          nowStub.returns(64_000);
          await goToAndRender(historyId);

          assert.deepStrictEqual(
            logStub
              .getCalls()
              .map((call) => call.args)
              .filter(([message]) => message === "Hologram: action"),
            [
              [
                "Hologram: action",
                ":awaiting_action",
                "executed in",
                "3000 ms",
              ],
            ],
          );
        } finally {
          logStub.restore();
          nowStub.restore();
        }
      });

      // The other action pauses without stopping at Task.await/1, so it keeps the lock.
      it("land their result only once no other action holds the lock", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        await action.resolve(resultWith("late"));

        let endOther;

        bodies.other_action = () =>
          new Promise((resolve) => (endOther = resolve));

        ActionScheduler.enqueue(actionNamed("other_action"));

        await goToAndRender(historyId);
        assert.isTrue(PageEpochs.isSettled());
        assert.isFalse(PageMount.isMounting);
        assert.isTrue(ActionLock.isHeld());

        ActionRunner.run();
        assert.notDeepEqual(pageState(), stateWith("late"));

        endOther(resultWith("other"));
        await clock.tickAsync(0);

        assert.isFalse(ActionLock.isHeld());
        assert.deepStrictEqual(pageState(), stateWith("late"));
        sinon.assert.notCalled(warnStub);
      });

      it("land their result on their own page when they settle while a restore waits for its chunks", async () => {
        PageCode.requestChunks(["LATE0001"]);
        await announceChunk("LATE0001");

        const historyId = await mountPage("PageA");
        const restoredPageAction = await startAwaiting();
        const otherHistoryId = await mountPage("PageB");
        const leftPageAction = await startAwaiting();
        const otherState = pageState();
        forgetChunks();

        const going = goTo(historyId);
        await clock.tickAsync(0);
        assert.equal(pageName(), "PageB");

        await restoredPageAction.resolve(resultWith("restored_page"));
        await leftPageAction.resolve(resultWith("left_page"));
        assert.strictEqual(pageState(), otherState);

        await announceChunk("LATE0001");
        await going;
        runFrame();
        assert.equal(pageName(), "PageA");
        assert.deepStrictEqual(pageState(), stateWith("restored_page"));

        await goToAndRender(otherHistoryId);
        assert.equal(pageName(), "PageB");
        assert.deepStrictEqual(pageState(), stateWith("left_page"));
        sinon.assert.notCalled(warnStub);
      });

      it("never land a result held before the logged-in user changed", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        await action.resolve(resultWith("late"));

        IdentityTracker.observe("tag-2");
        await goToAndRender(historyId);

        assert.equal(pageName(), "PageB");
        assert.notDeepEqual(pageState(), stateWith("late"));
        sinon.assert.calledOnce(fetchPageStub);

        // The page the server answers with.
        await fetchPageStub.firstCall.args[0](pagePayload("PageA"));
        runFrame();
        MountGate.settle();
        runFrame();

        assert.equal(pageName(), "PageA");
        assert.notDeepEqual(pageState(), stateWith("late"));
      });

      it("have their result dropped with a warning when they settle after the logged-in user changed", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        const epoch = PageEpochs.registryEpoch;
        await mountPage("PageB");

        IdentityTracker.observe("tag-2");
        await action.resolve(resultWith("late"));

        assert.deepStrictEqual(AwaitingActions.list(epoch), []);

        sinon.assert.calledOnceWithExactly(
          warnStub,
          "Hologram: dropped the result of an action whose page has been left:",
          ":awaiting_action",
        );

        await goToAndRender(historyId);
        assert.notDeepEqual(pageState(), stateWith("late"));
      });

      it("put their action, command and page on the restored page", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");

        recordState("next_action");

        const nextPage = Type.alias("Hologram.Test.Fixtures.Module7");

        await action.resolve(
          resultWith("late", {
            nextAction: Type.actionStruct({
              name: Type.atom("next_action"),
              params: Type.map(),
            }),
            nextCommand: Type.commandStruct({
              name: Type.atom("my_command"),
              params: Type.map(),
            }),
            nextPage: nextPage,
          }),
        );

        sinon.assert.notCalled(sendCommandStub);
        sinon.assert.notCalled(goToStub);

        await goToAndRender(historyId);

        assert.deepStrictEqual(ran, [
          "awaiting_action on PageA",
          "next_action on PageA",
        ]);

        assert.deepStrictEqual(seenStates, [stateWith("late")]);
        sinon.assert.calledOnceWithExactly(goToStub, nextPage);
        sinon.assert.calledOnce(sendCommandStub);

        const [command, epoch] = sendCommandStub.firstCall.args;

        assert.deepStrictEqual(
          Erlang_Maps["get/2"](Type.atom("name"), command),
          Type.atom("my_command"),
        );

        assert.equal(epoch, PageEpochs.registryEpoch);
      });

      it("hold the component's next action on the restored page until their result lands", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        await goToAndRender(historyId);

        recordState("my_action");
        ActionScheduler.enqueue(actionNamed("my_action"));
        assert.deepStrictEqual(ran, ["awaiting_action on PageA"]);

        await action.resolve(resultWith("late"));

        assert.deepStrictEqual(ran, [
          "awaiting_action on PageA",
          "my_action on PageA",
        ]);

        assert.deepStrictEqual(seenStates, [stateWith("late")]);
      });

      it("land their result before the component's overdue delayed action runs", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        recordState("my_action");
        schedule("my_action", 100);
        await mountPage("PageB");

        await action.resolve(resultWith("late"));
        clock.tick(1000);
        await goToAndRender(historyId);

        assert.deepStrictEqual(ran, [
          "awaiting_action on PageA",
          "my_action on PageA",
        ]);

        assert.deepStrictEqual(seenStates, [stateWith("late")]);
      });

      it("have an action that waited for them run on the restored page, on the state they bring", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        recordState("my_action");
        ActionScheduler.enqueue(actionNamed("my_action"));
        await mountPage("PageB");
        await goToAndRender(historyId);
        assert.deepStrictEqual(ran, ["awaiting_action on PageA"]);

        await action.resolve(resultWith("late"));

        assert.deepStrictEqual(ran, [
          "awaiting_action on PageA",
          "my_action on PageA",
        ]);

        assert.deepStrictEqual(seenStates, [stateWith("late")]);
        assert.deepStrictEqual(pageState(), stateWith("my_action"));
        sinon.assert.notCalled(warnStub);
      });

      it("have the actions that waited for them run in their order when they settle before Back", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();

        for (const name of ["action_1", "action_2", "action_3"]) {
          recordState(name);
          ActionScheduler.enqueue(actionNamed(name));
        }

        await mountPage("PageB");
        await action.resolve(resultWith("late"));
        assert.deepStrictEqual(ran, ["awaiting_action on PageA"]);

        await goToAndRender(historyId);

        assert.deepStrictEqual(ran, [
          "awaiting_action on PageA",
          "action_1 on PageA",
          "action_2 on PageA",
          "action_3 on PageA",
        ]);

        assert.deepStrictEqual(seenStates, [
          stateWith("late"),
          stateWith("action_1"),
          stateWith("action_2"),
        ]);

        sinon.assert.notCalled(warnStub);
      });

      it("release their component when they raise while the page is away", async () => {
        const historyId = await mountPage("PageA");
        const state = pageState();
        const action = await startAwaiting();
        await mountPage("PageB");

        await action.reject(new Error("action failed"));
        assert.deepStrictEqual(rejections.splice(0), ["action failed"]);

        await goToAndRender(historyId);
        recordState("my_action");
        ActionScheduler.enqueue(actionNamed("my_action"));

        assert.deepStrictEqual(seenStates, [state]);
      });

      it("release their component when they raise after Back", async () => {
        const historyId = await mountPage("PageA");
        const state = pageState();
        const action = await startAwaiting();
        await mountPage("PageB");
        await goToAndRender(historyId);

        recordState("my_action");
        ActionScheduler.enqueue(actionNamed("my_action"));
        assert.deepStrictEqual(seenStates, []);

        await action.reject(new Error("action failed"));
        assert.deepStrictEqual(rejections.splice(0), ["action failed"]);

        assert.deepStrictEqual(seenStates, [state]);
      });

      it("put no action or command for the user the tab took up while the restore waited", async () => {
        PageCode.requestChunks(["LATE0001"]);
        await announceChunk("LATE0001");

        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        forgetChunks();
        recordState("next_action");

        const changes = PageUser.actorKeyChanges();
        const changesStub = sinon.stub(PageUser, "actorKeyChanges");
        changesStub.returns(changes);

        try {
          const going = goTo(historyId);
          await clock.tickAsync(0);
          assert.equal(pageName(), "PageB");

          changesStub.returns(changes + 1);
          await announceChunk("LATE0001");
          await going;
          runFrame();

          await action.resolve(
            resultWith("late", {
              nextAction: Type.actionStruct({
                name: Type.atom("next_action"),
                params: Type.map(),
              }),
              nextCommand: Type.commandStruct({
                name: Type.atom("my_command"),
                params: Type.map(),
              }),
            }),
          );
        } finally {
          changesStub.restore();
        }

        assert.deepStrictEqual(pageState(), stateWith("late"));
        assert.deepStrictEqual(ran, ["awaiting_action on PageA"]);
        sinon.assert.notCalled(sendCommandStub);

        assert.deepStrictEqual(
          warnStub.getCalls().map((call) => call.args),
          [
            [
              "Hologram: dropped a command an action sent after the logged-in user changed:",
              ":my_command",
            ],
            [
              "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
              ":next_action",
            ],
          ],
        );
      });

      it("have another document ask for their page instead of restoring it", async () => {
        const historyId = await mountPage("PageA");
        await startAwaiting();
        await mountPage("PageB");

        await startAnotherDocument(historyId);
        await goTo(historyId);

        assert.equal(pageName(), "PageB");
        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      it("don't keep another document from restoring their page when they settle between its save and a navigation's frame", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();

        await mountPage("PageB", {
          beforeFrame: async () => {
            assert.equal(storedAwaitingActions(historyId).length, 1);
            await action.resolve(resultWith("late"));
          },
        });

        await clock.tickAsync(0);
        assert.deepStrictEqual(storedAwaitingActions(historyId), []);

        await startAnotherDocument(historyId);
        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        assert.deepStrictEqual(pageState(), stateWith("late"));
        sinon.assert.notCalled(fetchPageStub);
      });

      it("don't keep another document from restoring their page when they settle between its save and pagehide", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();

        BackForward.savePageSnapshot(true);
        assert.equal(storedAwaitingActions(historyId).length, 1);

        await action.resolve(resultWith("late"));
        hidePage();
        assert.deepStrictEqual(storedAwaitingActions(historyId), []);

        await mountPage("PageB");
        await startAnotherDocument(historyId);
        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        assert.deepStrictEqual(pageState(), stateWith("late"));
        sinon.assert.notCalled(fetchPageStub);
      });

      // Some browsers don't fire beforeunload, which saves the page.
      it("are stored as they are when a page restored in the same document is left through a document load with no save before", async () => {
        const historyId = await mountPage("PageA");
        const action = await startAwaiting();
        await mountPage("PageB");
        await goToAndRender(historyId);

        await action.resolve(resultWith("late"));
        assert.equal(storedAwaitingActions(historyId).length, 1);

        hidePage();
        assert.deepStrictEqual(storedAwaitingActions(historyId), []);
      });

      it("have another document ask for their page when they start between its save and the moment it's left", async () => {
        const historyId = await mountPage("PageA");
        await mountPage("PageB", {beforeFrame: startAwaiting});
        await clock.tickAsync(0);

        assert.equal(storedAwaitingActions(historyId).length, 1);

        await startAnotherDocument(historyId);
        await goTo(historyId);

        assert.equal(pageName(), "PageB");
        sinon.assert.calledOnce(fetchPageStub);
      });

      // Once the page is left, nothing tells any more that its own mount changed the user.
      it("put their action and command when they start between the page's save and its leaving, for the user the page's mount took up", async () => {
        const changes = PageUser.actorKeyChanges();
        const changesStub = sinon.stub(PageUser, "actorKeyChanges");
        changesStub.returns(changes);

        recordState("next_action");

        try {
          const historyId = await mountPage("PageA", {
            beforeMount: () => changesStub.returns(changes + 1),
          });

          let action;

          await mountPage("PageB", {
            beforeFrame: async () => {
              action = await startAwaiting(changes);
            },
          });

          await goToAndRender(historyId);

          await action.resolve(
            resultWith("late", {
              nextAction: Type.actionStruct({
                name: Type.atom("next_action"),
                params: Type.map(),
              }),
              nextCommand: Type.commandStruct({
                name: Type.atom("my_command"),
                params: Type.map(),
              }),
            }),
          );
        } finally {
          changesStub.restore();
        }

        assert.deepStrictEqual(ran, [
          "awaiting_action on PageA",
          "next_action on PageA",
        ]);

        sinon.assert.calledOnce(sendCommandStub);
        sinon.assert.notCalled(warnStub);
      });

      it("share their list with the snapshot another document stored", async () => {
        const historyId = await mountPage("PageA");
        await mountPage("PageB");

        let snapshot;
        const putSpy = sinon.spy(PageSnapshots, "put");

        try {
          await startAnotherDocument(historyId);
          snapshot = putSpy.lastCall.args[2];
        } finally {
          putSpy.restore();
        }

        await goToAndRender(historyId);
        await startAwaiting();

        assert.equal(snapshot.awaitingActions.length, 1);
      });
    });

    describe("from the replies to commands it sent", () => {
      const awaitReply = () =>
        AwaitedReplies.add(PageEpochs.registryEpoch, "my_command");

      const storedReplies = (historyId) =>
        storedSnapshot(historyId).awaitedReplies;

      let performanceNowStub;

      beforeEach(() => {
        performanceNowStub = sinon
          .stub(performance, "now")
          .callsFake(() => clock.now);
      });

      afterEach(() => {
        performanceNowStub.restore();
        BackForward.untaggedEntriesMayBeStale = false;
      });

      it("have another document ask for the page instead of restoring it", async () => {
        const historyId = await mountPage("PageA");
        awaitReply();
        await mountPage("PageB");

        await startAnotherDocument(historyId);
        await goTo(historyId);

        assert.equal(pageName(), "PageB");
        sinon.assert.calledOnce(fetchPageStub);

        assert.equal(fetchPageStub.firstCall.args[2].pagePath, ownUrl());
      });

      it("don't keep the same document from restoring the page, which takes over their list", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();
        const list = AwaitedReplies.list(PageEpochs.registryEpoch);
        await mountPage("PageB");

        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        assert.strictEqual(AwaitedReplies.list(PageEpochs.registryEpoch), list);
        assert.strictEqual(list[0], entry);
        sinon.assert.notCalled(fetchPageStub);
      });

      // The browser can bring the document back from its back/forward cache after that.
      it("have the same document ask for the page when leaving for another document failed one", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();
        await mountPage("PageB");

        Hologram.handleBeforeunloadEvent();
        clock.tick(10);
        AwaitedReplies.markFailed(entry);

        await goTo(historyId);

        assert.equal(pageName(), "PageB");
        sinon.assert.calledOnce(fetchPageStub);
      });

      // As in Safari on iPhone.
      it("have the same document ask for the page when it comes back from the browser's cache with one failed and beforeunload never fired", async () => {
        const stubs = [
          sinon.stub(Client, "connect"),
          sinon.stub(PageUser, "checkIdentity").resolves(),
          sinon.stub(Sse, "resume"),
        ];

        try {
          const historyId = await mountPage("PageA");
          const entry = awaitReply();
          await mountPage("PageB");

          AwaitedReplies.markFailed(entry);
          Hologram.handlePageshowEvent({persisted: true});

          await goTo(historyId);

          assert.equal(pageName(), "PageB");
          sinon.assert.calledOnce(fetchPageStub);
        } finally {
          stubs.forEach((stub) => stub.restore());
        }
      });

      it("don't keep the same document from restoring the page when one failed for another reason", async () => {
        const historyId = await mountPage("PageA");
        AwaitedReplies.markFailed(awaitReply());
        await mountPage("PageB");

        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        sinon.assert.notCalled(fetchPageStub);
      });

      it("don't keep another document from restoring the page when they come between its save and a navigation's frame", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        await mountPage("PageB", {
          beforeFrame: () => {
            assert.equal(storedReplies(historyId).length, 1);
            AwaitedReplies.remove(PageEpochs.componentsEpoch, entry);
          },
        });

        await clock.tickAsync(0);
        assert.deepStrictEqual(storedReplies(historyId), []);

        await startAnotherDocument(historyId);
        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        sinon.assert.notCalled(fetchPageStub);
      });

      it("have another document ask for the page when a command is sent between its save and a navigation's frame", async () => {
        const historyId = await mountPage("PageA");
        await mountPage("PageB", {beforeFrame: awaitReply});
        await clock.tickAsync(0);

        assert.equal(storedReplies(historyId).length, 1);

        await startAnotherDocument(historyId);
        await goTo(historyId);

        assert.equal(pageName(), "PageB");
        sinon.assert.calledOnce(fetchPageStub);
      });

      it("are stored as they are when one comes between the page's save and pagehide", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        BackForward.savePageSnapshot(true);
        assert.deepStrictEqual(storedReplies(historyId), [entry]);

        AwaitedReplies.remove(PageEpochs.registryEpoch, entry);
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), []);
      });

      it("are stored as they are when a command is sent between the page's save and pagehide", async () => {
        const historyId = await mountPage("PageA");

        BackForward.savePageSnapshot(true);
        assert.deepStrictEqual(storedReplies(historyId), []);

        const entry = awaitReply();
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), [entry]);
      });

      it("are stored as they are when one comes on a restored page left with no save before", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();
        await mountPage("PageB");
        await goToAndRender(historyId);

        AwaitedReplies.remove(PageEpochs.registryEpoch, entry);
        assert.equal(storedReplies(historyId).length, 1);

        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), []);
      });

      // Firefox fails the requests right after beforeunload, and pagehide comes only once the next
      // document's response arrives. The page is saved again then when anything else changed.
      it("still name a command the leaving failed, when pagehide comes long after it", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        Hologram.handleBeforeunloadEvent();
        clock.tick(10);
        AwaitedReplies.markFailed(entry);
        clock.tick(8_000);

        const laterEntry = awaitReply();
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), [entry, laterEntry]);
      });

      it("still name a command the leaving failed, when the visitor clicks the link again and again", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        Hologram.handleBeforeunloadEvent();
        clock.tick(10);
        AwaitedReplies.markFailed(entry);

        for (let count = 0; count < 2; count++) {
          clock.tick(6_000);
          Hologram.handleBeforeunloadEvent();
          assert.deepStrictEqual(storedReplies(historyId), [entry]);
        }

        clock.tick(6_000);

        const laterEntry = awaitReply();
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), [entry, laterEntry]);
      });

      // The network's failure, long after a leaving that was cancelled, can't be told from one of a
      // leaving that goes on.
      it("still name a command that failed after the beforeunload before the one that saves the page", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        Hologram.handleBeforeunloadEvent();
        clock.tick(6_000);
        AwaitedReplies.markFailed(entry);
        clock.tick(6_000);
        Hologram.handleBeforeunloadEvent();

        assert.deepStrictEqual(storedReplies(historyId), [entry]);
      });

      it("still name a command that failed long ago at pagehide when beforeunload never fired", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        AwaitedReplies.markFailed(entry);
        clock.tick(8_000);
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), [entry]);
      });

      it("no longer name a command that failed before the leaving, when pagehide comes long after it", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        AwaitedReplies.markFailed(entry);
        clock.tick(3_000);
        Hologram.handleBeforeunloadEvent();
        assert.deepStrictEqual(storedReplies(historyId), [entry]);

        clock.tick(3_000);

        const laterEntry = awaitReply();
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), [laterEntry]);
      });

      it("don't keep another document from restoring the page when a command failed long before the leaving", async () => {
        const historyId = await mountPage("PageA");
        const entry = awaitReply();

        AwaitedReplies.markFailed(entry);
        clock.tick(5_001);
        Hologram.handleBeforeunloadEvent();
        hidePage();

        assert.deepStrictEqual(storedReplies(historyId), []);

        await mountPage("PageB");
        await startAnotherDocument(historyId);
        await goToAndRender(historyId);

        assert.equal(pageName(), "PageA");
        sinon.assert.notCalled(fetchPageStub);
      });

      it("aren't saved again at pagehide when none changed", async () => {
        const historyId = await mountPage("PageA");
        awaitReply();
        await mountPage("PageB");
        await goToAndRender(historyId);

        const saveSpy = sinon.spy(BackForward, "savePageSnapshot");

        try {
          hidePage();
          sinon.assert.notCalled(saveSpy);
        } finally {
          saveSpy.restore();
        }
      });

      it("share their list with the snapshot another document stored", async () => {
        const historyId = await mountPage("PageA");
        await mountPage("PageB");

        let snapshot;
        const putSpy = sinon.spy(PageSnapshots, "put");

        try {
          await startAnotherDocument(historyId);
          snapshot = putSpy.lastCall.args[2];
        } finally {
          putSpy.restore();
        }

        await goToAndRender(historyId);
        const entry = awaitReply();

        assert.deepStrictEqual(snapshot.awaitedReplies, [entry]);
      });

      describe("sent for real", () => {
        const replyWith = (action = Type.nil(), chunks = []) => ({
          headers: new Headers(),
          ok: true,
          json: async () => ({
            action: serialized(action),
            chunks: chunks,
            selfEchoes: serialized(Type.list()),
            status: 1,
            subReceiptAdds: serialized(Type.list()),
            subReceiptDrops: serialized(Type.list()),
          }),
        });

        // Sends a command from the page on screen, and returns what settles its request.
        const sendCommand = () => {
          let fail, reply;

          globalThis.fetch = () =>
            new Promise((resolve, reject) => {
              fail = reject;
              reply = resolve;
            });

          const sending = Client.sendCommand(
            Type.commandStruct({
              name: Type.atom("my_command"),
              params: Type.map(),
              target: Type.bitstring("page"),
            }),
          ).catch((error) => error);

          return {
            fail: async () => {
              fail(new TypeError("Failed to fetch"));
              assert.instanceOf(await sending, HologramRuntimeError);
            },
            reply: async (...args) => {
              reply(replyWith(...args));
              assert.isUndefined(await sending);
            },
          };
        };

        const assertAskedFor = async (historyId) => {
          await startAnotherDocument(historyId);
          await goTo(historyId);

          assert.equal(pageName(), "PageB");
          sinon.assert.calledOnce(fetchPageStub);
        };

        const assertRestored = async (historyId) => {
          await startAnotherDocument(historyId);
          await goToAndRender(historyId);
          clock.tick(0);

          assert.equal(pageName(), "PageA");
          sinon.assert.notCalled(fetchPageStub);
        };

        let originalFetch;

        beforeEach(() => {
          originalFetch = globalThis.fetch;

          // What a command is sent with. The outer afterEach puts them back.
          App.instanceId = "my-instance";
          App.instanceToken = "my-instance-token";
        });

        afterEach(() => {
          globalThis.fetch = originalFetch;

          // An action one test leaves waiting for its chunk would run in the next.
          ScriptRegistry.waiters = [];
        });

        it("have another document ask for the page while one hasn't come", async () => {
          const historyId = await mountPage("PageA");
          sendCommand();
          await mountPage("PageB");

          await assertAskedFor(historyId);
        });

        // A browser fails the requests of a page being left before pagehide.
        it("have another document ask for the page when the request fails between its save and pagehide", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();

          Hologram.handleBeforeunloadEvent();
          await request.fail();

          // Has the page saved again at pagehide.
          schedule("my_action", 100);
          hidePage();
          assert.deepStrictEqual(storedActionNames(historyId), ["my_action"]);

          await mountPage("PageB");
          await assertAskedFor(historyId);
        });

        it("don't keep another document from restoring the page when one comes between its save and pagehide", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();

          Hologram.handleBeforeunloadEvent();
          assert.equal(storedReplies(historyId).length, 1);

          await request.reply();
          hidePage();
          assert.deepStrictEqual(storedReplies(historyId), []);

          await mountPage("PageB");
          await assertRestored(historyId);
        });

        it("don't keep another document from restoring the page when one with no action comes on another page", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await mountPage("PageB");
          assert.equal(storedReplies(historyId).length, 1);

          await request.reply();
          await clock.tickAsync(0);
          assert.deepStrictEqual(storedReplies(historyId), []);

          await assertRestored(historyId);
        });

        it("run their action in another document when one comes on another page", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await mountPage("PageB");

          await request.reply(actionNamed("my_action"));
          await clock.tickAsync(0);
          assert.deepStrictEqual(storedReplies(historyId), []);

          await assertRestored(historyId);
          assert.deepStrictEqual(ran, ["my_action on PageA"]);
        });

        it("have another document ask for the page while the action of one waits for its chunk", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await request.reply(actionNamed("my_action"), ["LATE0001"]);
          await mountPage("PageB");

          await assertAskedFor(historyId);
        });

        it("run their action in another document once its chunk loaded on another page", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await request.reply(actionNamed("my_action"), ["LATE0001"]);
          await mountPage("PageB");
          assert.equal(storedReplies(historyId).length, 1);

          await announceChunk("LATE0001");
          assert.deepStrictEqual(storedReplies(historyId), []);

          await assertRestored(historyId);
          assert.deepStrictEqual(ran, ["my_action on PageA"]);
        });

        it("have another document ask for the page when a chunk of the action of one failed to load", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await request.reply(actionNamed("my_action"), ["LATE0001"]);
          await mountPage("PageB");

          const [script] = chunkScripts();
          const errors = errorsRaisedLater(() => script.onerror());
          await clock.tickAsync(0);
          assert.lengthOf(errors, 1);

          await assertAskedFor(historyId);
        });

        it("leave the stored copy alone when one with no action comes after Back", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await mountPage("PageB");
          await goToAndRender(historyId);

          const putAgainSpy = sinon.spy(PageSnapshots, "putAgain");

          try {
            await request.reply();
            sinon.assert.notCalled(putAgainSpy);
          } finally {
            putAgainSpy.restore();
          }

          assert.deepStrictEqual(
            AwaitedReplies.list(PageEpochs.registryEpoch),
            [],
          );
        });

        it("land in the same document after Back", async () => {
          const historyId = await mountPage("PageA");
          const request = sendCommand();
          await mountPage("PageB");
          await goToAndRender(historyId);

          await request.reply(actionNamed("my_action"));
          clock.tick(0);

          assert.deepStrictEqual(ran, ["my_action on PageA"]);

          assert.deepStrictEqual(
            AwaitedReplies.list(PageEpochs.registryEpoch),
            [],
          );

          sinon.assert.notCalled(fetchPageStub);
        });
      });
    });
  });
});
