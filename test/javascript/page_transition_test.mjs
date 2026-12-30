"use strict";

import {
  assert,
  assertRaisedLater,
  clearIdentityTracker,
  defineRuntimeGlobals,
  errorsRaisedLater,
  ownUrl,
  registerWebApis,
  sinon,
  snapshotKeyOf,
  waitForEventLoop,
} from "./support/helpers.mjs";

import {
  bundlePath,
  bundleScript,
  chunkScript,
  fetchPageStub,
  payloadFor,
  registerPageLoadHooks,
  removeBundleScripts,
  seedCurrentPage,
  wireBundleScript,
  wireElement,
} from "./support/page_payloads.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Debouncer from "../../assets/js/debouncer.mjs";
import Deserializer from "../../assets/js/deserializer.mjs";
import ElementRefRegistry from "../../assets/js/element_ref_registry.mjs";
import EventListenerRegistry from "../../assets/js/event_listener_registry.mjs";
import EventListeners from "../../assets/js/event_listeners.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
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
import Renderer from "../../assets/js/renderer.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Throttler from "../../assets/js/throttler.mjs";
import Type from "../../assets/js/type.mjs";
import Vdom from "../../assets/js/vdom.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

const cid1 = Type.bitstring("my_component_1");
const module7 = Type.alias("Hologram.Test.Fixtures.Module7");

describe("PageTransition", () => {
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

    // The real one leaves a timer behind.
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

  // Most pages a test shows are never mounted, so what their mount would have taken in is dropped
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

  // Between a navigation's frame and its page's mount, the page on screen is the new one under
  // the new entry, while the registry still holds the page it was left from.
  describe("a page on its way", () => {
    let consoleErrorStub,
      frames,
      originalHistoryId,
      originalPagePath,
      originalPageUrl,
      originalUrl,
      pageModuleStub,
      reloadStub;

    // The snapshot saved under the given entry and URL. jsdom has no OPFS, so saves go to session
    // storage.
    const savedSnapshot = (historyId, url) => {
      const serialized = sessionStorage.getItem(
        PageSnapshots.key(historyId, url),
      );

      return serialized === null ? null : Deserializer.deserialize(serialized);
    };

    // Puts the page on screen, the bundle it waits on not loaded yet, and returns its entry's
    // id.
    const showPage = async (url, pageDigest) => {
      await Navigation.loadNewPage(url, payloadFor(pageDigest));
      frames.splice(0).forEach((frame) => frame());
      await waitForEventLoop();

      return BackForward.historyId;
    };

    beforeEach(() => {
      originalHistoryId = BackForward.historyId;
      originalPagePath = BackForward.pagePath;
      originalPageUrl = BackForward.pageUrl;
      originalUrl = window.location.href;

      // The tests have no OPFS, whose write fails and is logged.
      consoleErrorStub = sinon.stub(console, "error");
      reloadStub = sinon.stub(BackForward, "reloadHistoryEntry");

      // A page is on screen, under an entry of its own, so leaving it saves it.
      pageModuleStub = sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

      BackForward.historyId = "history-left-page";
      PageTransition.isPageOnItsWay = false;

      frames = [];
      window.requestAnimationFrame = (callback) => frames.push(callback);

      seedCurrentPage();
      sessionStorage.clear();
    });

    afterEach(() => {
      delete window.requestAnimationFrame;
      pageModuleStub.restore();
      reloadStub.restore();
      consoleErrorStub.restore();
      removeBundleScripts();
      sessionStorage.clear();

      history.replaceState(null, "", originalUrl);
      BackForward.historyId = originalHistoryId;
      PageTransition.isPageOnItsWay = false;
      BackForward.pagePath = originalPagePath;
      BackForward.pageUrl = originalPageUrl;
    });

    it("is not saved under its entry on a popstate", async () => {
      const historyId = await showPage("/target", "on-its-way-1");

      await BackForward.handlePopstateEvent({state: "history-elsewhere"});
      await waitForEventLoop();

      assert.isNull(savedSnapshot(historyId, "/target"));
    });

    it("is not saved under its entry on a beforeunload", async () => {
      const historyId = await showPage("/target", "on-its-way-2");

      Hologram.handleBeforeunloadEvent();

      assert.isNull(savedSnapshot(historyId, "/target"));
    });

    it("is not saved under its entry when a navigation takes over", async () => {
      const historyId = await showPage("/target", "on-its-way-3");

      await Navigation.loadNewPage("/second", payloadFor("on-its-way-4"));
      await waitForEventLoop();

      assert.isNull(savedSnapshot(historyId, "/target"));
    });

    it("is saved under its entry once its mount has taken in its data", async () => {
      const historyId = await showPage("/target", "on-its-way-5");

      // The page's bundle isn't recorded, so the tests after don't find its code in the tab. The
      // mount is stopped right after the registry takes the page in, before its first render.
      const recording = sinon.stub(LiveReload, "recordPageBundle");

      Hologram.dataLayer = {
        ingestMountData: () => {
          throw new Error("mount failed");
        },
        reconnectIfFollowed: () => null,
      };

      try {
        ScriptRegistry.statuses.set("on-its-way-5", "loaded");
        assert.throws(() => MountGate.settle(), "mount failed");
      } finally {
        Hologram.dataLayer = null;
        recording.restore();
        // A page whose mount raised isn't saved.
        PageMount.hasFailed = false;
        PageMount.isMounting = false;
      }

      // The page on screen is the one that mounted.
      pageModuleStub.restore();

      const componentRegistryEntries = ComponentRegistry.entries;

      try {
        Hologram.handleBeforeunloadEvent();
      } finally {
        ComponentRegistry.clear();
      }

      const snapshot = savedSnapshot(historyId, "/target");

      assert.deepStrictEqual(snapshot.pageModule, module7);

      assert.deepStrictEqual(
        snapshot.componentRegistryEntries,
        componentRegistryEntries,
      );
    });

    it("leaves the page being left saved under its own entry while a restore waits for the entry's page", async () => {
      const leftPageModule = pageModuleStub();

      const restoredPageModule = Type.atom(
        "Elixir.Hologram.Test.Fixtures.RestoredWhileOnItsWay",
      );

      const originalPageIdentityPeriod = PageUser.identityPeriod;

      // The entry's snapshot, saved when the browser was there, from a page whose code the tab
      // doesn't hold, for the identity that lasts now.
      IdentityTracker.init("1.tag-1");
      PageUser.identityPeriod = IdentityTracker.period;
      BackForward.historyId = "history-restored";
      BackForward.pageUrl = "/restored";
      history.replaceState("history-restored", "", "/restored");
      pageModuleStub.returns(restoredPageModule);

      Hologram.handleBeforeunloadEvent();

      BackForward.historyId = "history-left-page";
      BackForward.pageUrl = "/left";
      pageModuleStub.returns(leftPageModule);

      // The restore waits for the digest the server serves the entry's page under.
      const fetchPageDigestStub = sinon
        .stub(Client, "fetchPageDigest")
        .returns(new Promise(() => {}));

      try {
        BackForward.handlePopstateEvent({state: "history-restored"});
        await waitForEventLoop();

        assert.deepStrictEqual(
          PageTransition.loadingPageModule,
          restoredPageModule,
        );

        // What the popstate saved as it left the page.
        sessionStorage.clear();

        Hologram.handleBeforeunloadEvent();
      } finally {
        fetchPageDigestStub.restore();
        clearIdentityTracker();
        PageUser.identityPeriod = originalPageIdentityPeriod;
      }

      assert.equal(savedSnapshot("history-left-page", "/left").url, "/left");
    });
  });

  describe("fail()", () => {
    let giveUpStub;

    beforeEach(() => {
      giveUpStub = sinon.stub(ActionScheduler, "giveUpPendingJsInterop");
      MountGate.pendingMount = () => null;
    });

    afterEach(() => {
      giveUpStub.restore();
      MountGate.cancel();
    });

    it("gives up the page when the registry doesn't hold it", () => {
      PageEpochs.beginOnScreen();

      PageTransition.fail();

      assert.isNull(MountGate.pendingMount);
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.calledOnce(giveUpStub);
      sinon.assert.calledOnce(showNoticeStub);
    });

    it("keeps the page's epoch alive when the registry holds the page", () => {
      PageEpochs.beginOnScreen();
      PageEpochs.mount();

      PageTransition.fail();

      assert.isNull(MountGate.pendingMount);
      assert.isFalse(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.notCalled(giveUpStub);
      sinon.assert.calledOnce(showNoticeStub);
    });
  });

  // The page the server described is patched in as soon as it arrives, so it is on screen a
  // round trip after it was asked for rather than a round trip plus a bundle plus a render.
  describe("showing the page the server described", () => {
    let patchStub;

    beforeEach(() => {
      // jsdom has no rAF, and the patch runs inside one. Running it now keeps the test reading
      // top to bottom.
      window.requestAnimationFrame = (callback) => callback();
      seedCurrentPage();
    });

    afterEach(() => {
      delete window.requestAnimationFrame;
      PageTransition.isPageShown = false;
      PageRender.virtualDocument = null;

      patchStub?.restore();
      patchStub = null;

      removeBundleScripts();
    });

    // The point of carrying the state beside the render: it is readable without any element the
    // patch inserts. No boot data block exists in this tree at all.
    it("makes the page's mount data readable before the patch", async () => {
      await Navigation.loadNewPage("/target", payloadFor("mount-data"));

      // Nothing carried a block, so the mount can only read the payload.
      assert.isNull(document.querySelector("#hologram-boot-data"));
    });

    // That the mount then consumes it is a feature test's job - the mount is not reachable from
    // here, since it needs either the destination's code already registered or its bundle to
    // announce itself. What is provable here is that the payload's fields are decoded during
    // the swap: a field that cannot be read fails it, here a map whose entry is no pair.
    it("decodes the payload's mount data during the swap", async () => {
      const payload = {
        ...payloadFor("bad-registry"),
        componentRegistry: [4, {t: "m", d: ["i1"]}],
      };

      let thrown = null;

      try {
        await Navigation.loadNewPage("/target", payload);
      } catch (error) {
        thrown = error;
      }

      assert.isNotNull(thrown);
    });

    // The property the whole feature rests on: what the server described is on screen while the
    // page's own code is still in flight.
    // An entry with no state is taken for the page on screen only under its path.
    it("records the path the page is shown under", async () => {
      const originalHistoryId = BackForward.historyId;
      const originalPagePath = BackForward.pagePath;

      try {
        await Navigation.loadNewPage("/target-path", payloadFor("path"));

        assert.equal(BackForward.pagePath, "/target-path");
      } finally {
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
      }
    });

    // A snapshot of the page is kept under it.
    it("records the URL the page is shown under", async () => {
      const originalHistoryId = BackForward.historyId;
      const originalPagePath = BackForward.pagePath;
      const originalState = history.state;
      const originalUrl = window.location.href;

      BackForward.isPageAtLocation = false;

      try {
        await Navigation.loadNewPage(
          "/target-path?tab=1#section",
          payloadFor("url"),
        );

        assert.isTrue(BackForward.isPageAtLocation);
        assert.equal(BackForward.pageUrl, "/target-path?tab=1");
      } finally {
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        history.replaceState(originalState, null, originalUrl);
      }
    });

    // A popstate listener of the app's that runs before Hologram's can stop the event.
    it("ends the wait for a popstate that app code stopped", async () => {
      const originalHistoryId = BackForward.historyId;
      const originalPagePath = BackForward.pagePath;
      const originalState = history.state;
      const originalUrl = window.location.href;

      let listener;

      globalThis.navigation = {
        addEventListener: (_eventName, callback) => {
          listener = callback;
        },
      };

      try {
        BackForward.listenForEntryChange();
        listener({navigationType: "traverse"});

        await Navigation.loadNewPage("/target-path", payloadFor("stopped"));

        // App code changes the URL of the page shown.
        history.replaceState(history.state, null, "/target-path?filter=x");
        listener({navigationType: "replace"});

        assert.equal(BackForward.pageUrl, "/target-path?filter=x");
      } finally {
        delete globalThis.navigation;
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        history.replaceState(originalState, null, originalUrl);
      }
    });

    it("records the URL of the entry the page goes into", async () => {
      const originalHistoryId = BackForward.historyId;
      const originalPagePath = BackForward.pagePath;

      const originalState = history.state;
      const originalUrl = window.location.href;
      const originalLength = history.length;

      BackForward.isPageAtLocation = false;

      try {
        await Navigation.loadNewPage(
          "/entry-path?tab=1",
          payloadFor("entry-url"),
          0,
          "history-entry-url",
        );

        assert.equal(history.length, originalLength);
        assert.equal(history.state, "history-entry-url");
        assert.isTrue(BackForward.isPageAtLocation);
        assert.equal(BackForward.pageUrl, "/entry-path?tab=1");
      } finally {
        BackForward.historyId = originalHistoryId;
        BackForward.pagePath = originalPagePath;
        history.replaceState(originalState, null, originalUrl);
      }
    });

    it("puts the page on screen before its bundle has run", async () => {
      await Navigation.loadNewPage("/target", payloadFor("aaa", "new content"));

      assert.include(document.body.textContent, "new content");
      assert.equal(ScriptRegistry.statuses.get("aaa"), "requested");
    });

    // The swap advances the epoch of what is displayed while the registry's epoch stays put -
    // the gap between the two is what marks the transition window until the mount closes it.
    it("advances the epoch of what is on screen ahead of the registry", async () => {
      assert.equal(PageEpochs.domEpoch, 0);
      assert.equal(PageEpochs.registryEpoch, 0);

      await Navigation.loadNewPage("/target", payloadFor("epoch1"));

      assert.equal(PageEpochs.domEpoch, 1);
      assert.equal(PageEpochs.registryEpoch, 0);
    });

    it("calls off the binding of the left page's subscriptions once the page is left", async () => {
      let domEpochAtAbort = null;

      const abortStub = sinon
        .stub(Client, "abortBinding")
        .callsFake(() => (domEpochAtAbort = PageEpochs.domEpoch));

      try {
        await Navigation.loadNewPage("/target", payloadFor("binding-left"));

        sinon.assert.calledOnce(abortStub);
        assert.equal(domEpochAtAbort, 1);
      } finally {
        abortStub.restore();
      }
    });

    // The destination is on screen from the patch onward, but its mount waits on the bundle -
    // so a dispatch that fires in between would run against a registry that is still the
    // previous page's, and render that page over the destination.
    it("drops a pending action before the destination is patched in", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      const executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      try {
        ActionScheduler.schedule(
          Type.actionStruct({
            name: Type.atom("stale"),
            params: Type.map(),
            target: cid1,
            delay: Type.integer(100),
          }),
        );

        await Navigation.loadNewPage("/target", payloadFor("ddd"));

        clock.tick(5000);

        sinon.assert.notCalled(executeActionStub);
      } finally {
        clock.restore();
        executeActionStub.restore();
      }
    });

    // Everything the destination arms carries the destination's epoch, and the registry cannot
    // answer for that page until it mounts - so it waits rather than running against the page
    // being left, and rather than being swept.
    it("holds what the destination arms until the mount", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      const executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      const warnStub = sinon.stub(console, "warn");

      try {
        await Navigation.loadNewPage("/target", payloadFor("fff"));

        const action = Type.actionStruct({
          name: Type.atom("armed_by_destination"),
          params: Type.map(),
          target: cid1,
        });

        ActionScheduler.schedule(action, PageEpochs.domEpoch);
        clock.tick(5000);

        sinon.assert.notCalled(executeActionStub);

        // A held action and a dropped one both leave ActionRunner.execute uncalled. The absence of the
        // warning is what says this one is waiting rather than gone.
        sinon.assert.notCalled(warnStub);
      } finally {
        clock.restore();
        executeActionStub.restore();
        warnStub.restore();
      }
    });

    // An action that reasoned about the registry - a server push, a command's reply - was right
    // about the page it saw, but that page is being left, so it goes no further.
    it("drops what reasoned about the page being left", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      const executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      const warnStub = sinon.stub(console, "warn");

      try {
        await Navigation.loadNewPage("/target", payloadFor("iii"));

        ActionScheduler.schedule(
          Type.actionStruct({
            name: Type.atom("armed_by_the_registry"),
            params: Type.map(),
            target: cid1,
          }),
        );

        clock.tick(5000);

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        clock.restore();
        executeActionStub.restore();
        warnStub.restore();
      }
    });

    // The widest window a dispatch can outlive its page in is the one its own delay gives it -
    // the timer survives the navigation. No page is mounted here, so none is saved when it's left, and
    // the action is dropped once the delay is up, rather than wait for its page to be restored.
    it("doesn't run an action whose delay outlives the page that armed it", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      const executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      const pageModuleStub = sinon.stub(MountedPage, "module").returns(null);
      const warnStub = sinon.stub(console, "warn");

      try {
        ActionScheduler.schedule(
          Type.actionStruct({
            name: Type.atom("armed_before_the_swap"),
            params: Type.map(),
            target: cid1,
            delay: Type.integer(3000),
          }),
        );

        clock.tick(1000);
        sinon.assert.notCalled(executeActionStub);

        await Navigation.loadNewPage("/target", payloadFor("jjj"));

        clock.tick(5000);

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.calledOnce(warnStub);
      } finally {
        clock.restore();
        executeActionStub.restore();
        pageModuleStub.restore();
        warnStub.restore();
      }
    });

    // Nothing about the rule is per-action: nothing the page being left had in flight runs, whatever
    // delay each was given. No page is mounted here either.
    it("doesn't run any action the page being left had pending", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      const executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      const pageModuleStub = sinon.stub(MountedPage, "module").returns(null);
      const warnStub = sinon.stub(console, "warn");

      const pending = (name, delay) =>
        Type.actionStruct({
          name: Type.atom(name),
          params: Type.map(),
          target: cid1,
          delay: Type.integer(delay),
        });

      try {
        ActionScheduler.schedule(pending("pending_immediate", 0));
        ActionScheduler.schedule(pending("pending_100ms", 100));
        ActionScheduler.schedule(pending("pending_300ms", 300));

        await Navigation.loadNewPage("/target", payloadFor("kkk"));

        clock.tick(1000);

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.calledThrice(warnStub);
      } finally {
        clock.restore();
        executeActionStub.restore();
        pageModuleStub.restore();
        warnStub.restore();
      }
    });

    // The destination's script runs during the patch, which for a page whose bundle is still
    // being fetched is a whole fetch before the mount - so dispatching then would resolve the
    // target against the page being left rather than against the page that carries the script.
    it("holds an action the destination's script dispatches before the mount", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      const executeActionStub = sinon
        .stub(ActionRunner, "execute")
        .callsFake((_action) => null);

      const pageModuleStub = sinon
        .stub(MountedPage, "module")
        .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

      const warnStub = sinon.stub(console, "warn");

      try {
        await Navigation.loadNewPage("/target", payloadFor("ggg"));

        ActionScheduler.dispatch("dispatched_by_script", "page", {value: 99});

        clock.tick(5000);

        sinon.assert.notCalled(executeActionStub);

        // A held action and a dropped one both leave ActionRunner.execute uncalled. The absence of the
        // warning is what says the script's dispatch is waiting for its page rather than having
        // been resolved against the page being left.
        sinon.assert.notCalled(warnStub);
      } finally {
        clock.restore();
        executeActionStub.restore();
        pageModuleStub.restore();
        warnStub.restore();
      }
    });

    // A debounce holds its dispatch in a timer, and a timer outlives the page that armed it.
    // The destination is on screen from the patch onward and, when its bundle has still to
    // arrive, stays that way for a whole round trip before the mount - long enough for a window
    // opened on the page being left to elapse against the page that replaced it.
    it("drops a debounced dispatch the page being left had pending", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      const element = document.createElement("div");

      let dispatched = false;

      try {
        Debouncer.run(element, "my_slot", 2000, () => (dispatched = true));

        await Navigation.loadNewPage("/target", payloadFor("debounce-pending"));

        clock.tick(5000);

        assert.isFalse(dispatched);
      } finally {
        clock.restore();
      }
    });

    // The trailing edge is the throttle's equivalent of a pending debounce: a call held for the
    // end of a window that has not closed yet.
    it("drops a throttled dispatch the page being left was holding", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      const element = document.createElement("div");

      let leadingEdgeCount = 0;
      let trailingEdgeCount = 0;

      try {
        Throttler.run(element, "my_slot", 2000, () => leadingEdgeCount++);
        Throttler.run(element, "my_slot", 2000, () => trailingEdgeCount++);

        assert.equal(leadingEdgeCount, 1);
        assert.equal(trailingEdgeCount, 0);

        await Navigation.loadNewPage("/target", payloadFor("throttle-held"));

        clock.tick(5000);

        assert.equal(leadingEdgeCount, 1);
        assert.equal(trailingEdgeCount, 0);
      } finally {
        clock.restore();
      }
    });

    // A statement about the registries, not a scenario the browser reaches: a destination's
    // bindings are wired by the mount's render, not by the navigation's patch, so nothing it
    // owns can arm a window before it mounts. What this pins is that starting a navigation
    // schedules no later sweep.
    it("keeps a debounced dispatch armed after the navigation began", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      const element = document.createElement("div");

      let dispatched = false;

      try {
        await Navigation.loadNewPage("/target", payloadFor("debounce-armed"));

        Debouncer.run(element, "my_slot", 2000, () => (dispatched = true));

        clock.tick(5000);

        assert.isTrue(dispatched);
      } finally {
        clock.restore();
      }
    });

    it("clears the elements the refs of the page being left named", async () => {
      const element = document.createElement("div");

      ElementRefRegistry.replace(
        new Map([[Type.encodeMapKey(Type.atom("search")), element]]),
        Type.alias("MyLeftPage"),
      );

      await Navigation.loadNewPage("/target", payloadFor("refs-left"));

      assert.isNull(ElementRefRegistry.get(Type.atom("search")));
      assert.isNull(ElementRefRegistry.pageModule);
    });

    // A registry listener - a <window>/<document> binding, a click_outside, a reach or resize
    // observer - is attached to a target the patch does not own, so it is the one kind of
    // listener that outlives the markup it was rendered for. One left alive would observe the
    // patch itself and dispatch with the destination's epoch.
    it("detaches the listeners of the page being left", async () => {
      const handler = sinon.spy();

      try {
        EventListenerRegistry.reconcile([
          {
            target: window,
            ...EventListeners.domEvent(window, "keydown"),
            handler,
          },
        ]);

        await Navigation.loadNewPage("/target", payloadFor("listeners-left"));

        window.dispatchEvent(new KeyboardEvent("keydown"));

        sinon.assert.notCalled(handler);
      } finally {
        EventListenerRegistry.detachAll();
      }
    });

    // The order is the design: a synchronous event the patch itself causes (Chrome fires blur
    // on a focused element being removed) must already find no listener.
    it("detaches them before the patch", async () => {
      const handler = sinon.spy();

      patchStub = sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
        window.dispatchEvent(new KeyboardEvent("keydown"));
        return PageRender.virtualDocument;
      });

      try {
        EventListenerRegistry.reconcile([
          {
            target: window,
            ...EventListeners.domEvent(window, "keydown"),
            handler,
          },
        ]);

        await Navigation.loadNewPage("/target", payloadFor("listeners-patch"));

        sinon.assert.calledOnce(patchStub);
        sinon.assert.notCalled(handler);
      } finally {
        EventListenerRegistry.detachAll();
      }
    });

    it("fetches the bundle of a page this client has not run before", async () => {
      await Navigation.loadNewPage("/target", payloadFor("bbb"));

      assert.isNotNull(bundleScript("bbb"));
      assert.equal(ScriptRegistry.statuses.get("bbb"), "requested");
    });

    // A navigation superseded before the mount still runs the bundle once it arrives, so a live
    // reload must know of it (see LiveReload.handleReload()).
    it("records the page's bundle digest when it asks for the bundle, before the mount", async () => {
      try {
        LiveReload.requestedPageDigests = new Map();

        await Navigation.loadNewPage("/target", payloadFor("requested-digest"));

        assert.isNotNull(MountGate.pendingMount);

        assert.deepStrictEqual(
          LiveReload.requestedPageDigests,
          new Map([
            [
              "Elixir.Hologram.Test.Fixtures.Module7",
              new Set(["requested-digest"]),
            ],
          ]),
        );

        assert.equal(
          PageTransition.loadingPageModule.value,
          "Elixir.Hologram.Test.Fixtures.Module7",
        );
      } finally {
        LiveReload.requestedPageDigests = new Map();
      }
    });

    // The mount is what registers the page's code and converges the two epochs, and it cannot
    // run before the code it mounts is defined.
    it("holds the mount until the page's bundle has announced itself", async () => {
      await Navigation.loadNewPage("/target", payloadFor("held"));

      assert.deepStrictEqual(Array.from(MountGate.requiredDigests), ["held"]);
      assert.isNotNull(MountGate.pendingMount);
      assert.equal(PageEpochs.domEpoch, 1);
      assert.equal(PageEpochs.registryEpoch, 0);
    });

    // A script is keyed by the source it loads, so a bundle already in the document would be
    // adopted rather than run, and one only in memory would run a second time. Neither can
    // announce the mount, so the patch never carries the bundle.
    it("keeps the page's bundle out of the patch", async () => {
      patchStub = sinon
        .stub(Vdom, "patchVirtualDocument")
        .returns(PageRender.virtualDocument);

      await Navigation.loadNewPage("/target", payloadFor("ccc"));

      const patchedHead = patchStub.firstCall.args[1].children.find(
        (child) => child?.sel === "head",
      );

      assert.deepStrictEqual(patchedHead.children, []);
    });

    // The patch is where the page appears, so it is where its autofocus lands: in the same frame
    // as the markup, before the bundle has even been asked for.
    it("focuses the destination's autofocus element as its markup appears", async () => {
      const payload = {
        ...payloadFor("focus"),
        tree: [
          wireElement(
            "html",
            [],
            [
              wireElement("head", [], [wireBundleScript("focus")]),
              wireElement(
                "body",
                [],
                [wireElement("input", ["id", "search", "autofocus", null])],
              ),
            ],
          ),
        ],
      };

      await Navigation.loadNewPage("/target", payload);

      const search = document.getElementById("search");

      assert.strictEqual(document.activeElement, search);

      search.blur();
      search.remove();
    });

    // The left page's focused element may survive the patch - the diff keeps a node whose
    // place matches - and a document load starts with nothing focused.
    it("starts the destination with nothing focused when it declares no focus", async () => {
      const field = document.createElement("input");
      field.id = "left_page_field";
      document.body.appendChild(field);
      field.focus();

      try {
        await Navigation.loadNewPage("/target", payloadFor("blank"));

        assert.strictEqual(document.activeElement, document.body);
      } finally {
        field.remove();
      }
    });

    it("patches as a page arrival and records that the page is shown", async () => {
      let isPageArrivalDuringPatch = null;

      patchStub = sinon.stub(Vdom, "patchVirtualDocument").callsFake(() => {
        isPageArrivalDuringPatch = Renderer.isPageArrival;
        return PageRender.virtualDocument;
      });

      await Navigation.loadNewPage("/target", payloadFor("arrival"));

      assert.isTrue(isPageArrivalDuringPatch);
      assert.isFalse(Renderer.isPageArrival);
      assert.isTrue(PageTransition.isPageShown);
    });
  });

  // A value of a struct type whose protocol implementations no bundle carries needs the chunks
  // that hold them, and so does the page's own code for the types it names. The server says
  // which, by digest.
  describe("chunks the page needs", () => {
    const payloadWithChunks = (pageDigest, chunkDigests) => ({
      ...payloadFor(pageDigest),
      chunks: chunkDigests,
    });

    beforeEach(() => {
      window.requestAnimationFrame = (callback) => callback();
      seedCurrentPage();

      // Some of these tests restore a snapshot, which takes one taken for the current identity.
      IdentityTracker.init("1.tag-1");
    });

    afterEach(() => {
      delete window.requestAnimationFrame;
      PageRender.virtualDocument = null;
      removeBundleScripts();
      clearIdentityTracker();
      PageUser.identityPeriod = null;
    });

    it("are fetched", async () => {
      await Navigation.loadNewPage(
        "/target",
        payloadWithChunks("chunks-1", ["AAAAAAAA", "BBBBBBBB"]),
      );

      assert.isNotNull(chunkScript("AAAAAAAA"));
      assert.isNotNull(chunkScript("BBBBBBBB"));
      assert.equal(ScriptRegistry.statuses.get("AAAAAAAA"), "requested");
      assert.equal(ScriptRegistry.statuses.get("BBBBBBBB"), "requested");
    });

    it("are not fetched again when the tab has them", async () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      await Navigation.loadNewPage(
        "/target",
        payloadWithChunks("chunks-2", ["AAAAAAAA", "BBBBBBBB"]),
      );

      assert.isNull(chunkScript("AAAAAAAA"));
      assert.isNotNull(chunkScript("BBBBBBBB"));
    });

    it("hold the mount with the page's bundle until all have announced themselves", async () => {
      ScriptRegistry.statuses.set("AAAAAAAA", "loaded");

      await Navigation.loadNewPage(
        "/target",
        payloadWithChunks("chunks-3", ["AAAAAAAA", "BBBBBBBB"]),
      );

      assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
        "chunks-3",
        "AAAAAAAA",
        "BBBBBBBB",
      ]);

      assert.isNotNull(MountGate.pendingMount);
    });

    it("are none for a payload that names none", async () => {
      await Navigation.loadNewPage("/target", payloadFor("chunks-4"));

      assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
        "chunks-4",
      ]);
    });

    it("are fetched again when one fails to load, and hold the mount until then", async () => {
      const clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

      try {
        await Navigation.loadNewPage(
          "/target",
          payloadWithChunks("chunks-5", ["AAAAAAAA"]),
        );

        assertRaisedLater(
          () => chunkScript("AAAAAAAA").onerror(),
          HologramRuntimeError,
          "Failed to load script: /hologram/chunk-AAAAAAAA.js",
        );

        assert.isNotNull(MountGate.pendingMount);
        assert.isNull(chunkScript("AAAAAAAA"));

        clock.tick(1000);

        assert.isNotNull(chunkScript("AAAAAAAA"));
      } finally {
        PageCodeRetry.reset();
        clock.restore();
      }
    });

    // A navigation from the server takes over from a restore still waiting for its chunks. The
    // chunk is the navigation's now, so it is fetched again for the navigation like any other
    // chunk, and the restore, superseded, does nothing about its failure.
    it("hold the mount when one a superseded restore waited for too fails to load", async () => {
      const instanceId = App.instanceId;
      const instanceToken = App.instanceToken;

      const pageSnapshot = {
        chunkDigests: ["AAAAAAAA"],
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "superseded-restore-instance",
        instanceToken: "superseded-restore-instance-token",
        pageDigest: "superseded-1",
        pageModule: Type.atom(
          "Elixir.Hologram.Test.Fixtures.SupersededRestore",
        ),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      sessionStorage.setItem(
        snapshotKeyOf("history-superseded"),
        Serializer.serialize(pageSnapshot, "client"),
      );

      const consoleErrorStub = sinon.stub(console, "error");

      const fetchStub = sinon
        .stub(Client, "fetchPageDigest")
        .callsFake((_pageModule, onSuccess) => {
          if (onSuccess) {
            onSuccess("superseded-1");
          }

          return Promise.resolve("superseded-1");
        });

      try {
        await BackForward.handlePopstateEvent({state: "history-superseded"});

        await Navigation.loadNewPage(
          "/target",
          payloadWithChunks("chunks-8", ["AAAAAAAA"]),
        );

        assertRaisedLater(
          () => chunkScript("AAAAAAAA").onerror(),
          HologramRuntimeError,
          "Failed to load script: /hologram/chunk-AAAAAAAA.js",
        );

        await new Promise((resolve) => setTimeout(resolve, 0));

        assert.isNotNull(MountGate.pendingMount);
        assert.isTrue(PageCodeRetry.entries.has("AAAAAAAA"));
        assert.strictEqual(App.instanceId, instanceId);

        // The entry's page is not asked for either: the navigation is somewhere else by now.
        sinon.assert.notCalled(fetchPageStub);
      } finally {
        fetchStub.restore();
        consoleErrorStub.restore();
        LiveReload.pageBundleDigests.delete(pageSnapshot.pageModule.value);
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
      }
    });

    // While a restore waits for its chunks the tab still holds the page being left, so a snapshot
    // saved then is that page's, and the entry the browser went to keeps its own.
    it("leave the snapshot of an entry whose restore still waits for them as it was", async () => {
      const instanceId = App.instanceId;
      const instanceToken = App.instanceToken;

      const pageSnapshot = {
        chunkDigests: ["AAAAAAAA"],
        componentRegistryEntries: Type.map(),
        identityPeriod: IdentityTracker.period,
        instanceId: "waiting-restore-instance",
        instanceToken: "waiting-restore-instance-token",
        pageModule: Type.atom("Elixir.Hologram.Test.Fixtures.WaitingRestore"),
        pageParams: Type.map(),
        scrollPosition: [0, 0],
        subscriptionReceipts: [],
        url: ownUrl(),
      };

      const snapshotKey = snapshotKeyOf("history-waiting");
      const storedSnapshot = Serializer.serialize(pageSnapshot, "client");

      sessionStorage.setItem(snapshotKey, storedSnapshot);

      const consoleErrorStub = sinon.stub(console, "error");
      const fetchStub = sinon.stub(Client, "fetchPageDigest");

      try {
        await BackForward.handlePopstateEvent({state: "history-waiting"});

        // A navigation saves the page it leaves.
        await Navigation.loadNewPage("/target", payloadFor("chunks-9"));

        assert.strictEqual(sessionStorage.getItem(snapshotKey), storedSnapshot);
      } finally {
        // The restore is settled, so that it does not stay in flight for the tests that follow.
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "AAAAAAAA"},
        ];

        ScriptRegistry.defineLoaded({});
        await new Promise((resolve) => setTimeout(resolve, 0));

        fetchStub.restore();
        consoleErrorStub.restore();
        sessionStorage.clear();
        ComponentRegistry.clear();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
      }
    });

    // The chunk of a page left behind by a later navigation is no longer what the mount waits
    // for, so its failure says nothing about the navigation now in flight.
    it("leave a later navigation's mount waiting when one of an earlier navigation fails", async () => {
      await Navigation.loadNewPage(
        "/target-1",
        payloadWithChunks("chunks-6", ["AAAAAAAA"]),
      );

      const supersededScript = chunkScript("AAAAAAAA");

      await Navigation.loadNewPage(
        "/target-2",
        payloadWithChunks("chunks-7", ["BBBBBBBB"]),
      );

      assert.lengthOf(
        errorsRaisedLater(() => supersededScript.onerror()),
        1,
      );

      assert.deepStrictEqual(Array.from(MountGate.requiredDigests), [
        "chunks-7",
        "BBBBBBBB",
      ]);

      assert.isNotNull(MountGate.pendingMount);
    });
  });

  // A bundle that never loads would otherwise leave the page unresponsive in silence: it never
  // announces itself, so the mount never runs.
  describe("page bundle that fails to load", () => {
    beforeEach(() => {
      window.requestAnimationFrame = (callback) => callback();
      seedCurrentPage();
    });

    afterEach(() => {
      delete window.requestAnimationFrame;
      PageRender.virtualDocument = null;
      removeBundleScripts();

      // The mount data of a page that never mounted, which the next test's mount would read.
      MountData.drop();
    });

    it("raises rather than leaving the navigation unfinished", async () => {
      await Navigation.loadNewPage("/target-eee", payloadFor("eee"));

      const script = bundleScript("eee");

      assert.isNotNull(script);

      assertRaisedLater(
        () => script.onerror(),
        HologramRuntimeError,
        `Failed to load script: ${bundlePath("eee")}`,
      );
    });

    it("keeps the mount that waits for the bundle", async () => {
      await Navigation.loadNewPage("/target-fff", payloadFor("fff"));

      assert.isNotNull(MountGate.pendingMount);

      assert.lengthOf(
        errorsRaisedLater(() => bundleScript("fff").onerror()),
        1,
      );

      assert.isNotNull(MountGate.pendingMount);
      assert.isFalse(PageEpochs.deadEpochs.has(PageEpochs.latest()));
    });

    // The bundle of a page left behind by a later navigation is no longer what the mount waits
    // for, so its failure says nothing about the navigation now in flight.
    it("leaves a later navigation's mount waiting", async () => {
      await Navigation.loadNewPage("/target-iii", payloadFor("iii"));
      const supersededScript = bundleScript("iii");

      await Navigation.loadNewPage("/target-jjj", payloadFor("jjj"));

      assert.lengthOf(
        errorsRaisedLater(() => supersededScript.onerror()),
        1,
      );

      assert.deepStrictEqual(Array.from(MountGate.requiredDigests), ["jjj"]);
      assert.isNotNull(MountGate.pendingMount);
    });

    // A new need for the bundle is a new attempt at it.
    it("fetches the bundle again on the next navigation to the page", async () => {
      await Navigation.loadNewPage("/target-kkk", payloadFor("kkk"));

      const failedScript = bundleScript("kkk");
      assert.lengthOf(
        errorsRaisedLater(() => failedScript.onerror()),
        1,
      );

      await Navigation.loadNewPage("/target-kkk", payloadFor("kkk"));

      assert.isNotNull(bundleScript("kkk"));
      assert.equal(ScriptRegistry.statuses.get("kkk"), "requested");
      assert.isNotNull(MountGate.pendingMount);
    });

    describe("fetched again", () => {
      let clock, executeActionStub, warnStub;

      // Loads the page, with a mount in place of its own.
      const loadPage = async (pageDigest) => {
        await Navigation.loadNewPage(
          `/target-${pageDigest}`,
          payloadFor(pageDigest),
        );

        const mount = sinon.spy();
        MountGate.pendingMount = mount;

        return mount;
      };

      const failBundle = (pageDigest) =>
        errorsRaisedLater(() => bundleScript(pageDigest).onerror());

      const loadBundle = (pageDigest) => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: pageDigest},
        ];

        PageCode.defineLoadedScripts();
      };

      const scheduleAction = () =>
        ActionScheduler.schedule(
          Type.actionStruct({
            name: Type.atom("after_bundle_failure"),
            params: Type.map(),
            target: cid1,
          }),
          PageEpochs.domEpoch,
        );

      beforeEach(() => {
        clock = sinon.useFakeTimers({shouldClearNativeTimers: true});

        executeActionStub = sinon
          .stub(ActionRunner, "execute")
          .callsFake((_action) => null);

        warnStub = sinon.stub(console, "warn");
        showNoticeStub.restore();
      });

      afterEach(() => {
        PageCodeRetry.reset();
        PageFailureNotice.reset();
        clock.restore();
        executeActionStub.restore();
        warnStub.restore();
        ActionQueue.drain();
      });

      it("mounts the page once a later fetch gets the bundle", async () => {
        const mount = await loadPage("lll");

        failBundle("lll");
        assert.isNull(bundleScript("lll"));

        clock.tick(1000);
        assert.isNotNull(bundleScript("lll"));
        sinon.assert.notCalled(mount);

        loadBundle("lll");
        sinon.assert.calledOnce(mount);
      });

      it("raises the first failure only", async () => {
        await loadPage("mmm");

        assert.lengthOf(failBundle("mmm"), 1);

        for (const delay of [1000, 2000, 4000]) {
          clock.tick(delay);
          assert.deepStrictEqual(failBundle("mmm"), []);
        }
      });

      // The count of navigations moves with the click, and the visitor stays on this page.
      it("goes on when the request for the page of a clicked link fails", async () => {
        await loadPage("nnn");
        failBundle("nnn");

        Navigation.begin();
        clock.tick(1000);

        assert.isNotNull(bundleScript("nnn"));
      });

      it("ends once another page is shown", async () => {
        await loadPage("ooo");
        failBundle("ooo");
        await loadPage("ppp");

        clock.tick(60_000);

        assert.isNull(bundleScript("ooo"));
      });

      it("takes the notice down when another page is shown, which can show its own after this one was put away", async () => {
        const notice = () =>
          document.getElementById("hologram-page-failure-notice");

        await loadPage("sss");
        failBundle("sss");
        clock.tick(1000);
        failBundle("sss");

        assert.isNotNull(notice());

        await loadPage("ttt");

        assert.isNull(notice());

        failBundle("ttt");
        clock.tick(1000);
        failBundle("ttt");
        notice().querySelectorAll("button")[1].click();

        clock.tick(2000);
        failBundle("ttt");

        assert.isNull(notice());

        await loadPage("uuu");
        failBundle("uuu");
        clock.tick(1000);
        failBundle("uuu");

        assert.isNotNull(notice());
      });

      it("holds a dispatch", async () => {
        await loadPage("qqq");
        failBundle("qqq");

        scheduleAction();
        clock.tick(0);

        sinon.assert.notCalled(executeActionStub);
        sinon.assert.notCalled(warnStub);
        assert.lengthOf(ActionQueue.drain(), 1);
      });

      // The file is the same each time. The mount that would have answered for this page is never
      // going to run, so nothing it carries can be resolved. Holding would swallow every later
      // dispatch for the rest of the session, so the epoch is recorded dead and what belongs to it
      // is dropped - and said.
      it("isn't when the bundle can't run, which ends the navigation and drops a dispatch", async () => {
        const mount = await loadPage("hhh");

        assertRaisedLater(
          () => bundleScript("hhh").onload(),
          HologramRuntimeError,
          `Failed to run script: ${bundlePath("hhh")}`,
        );

        assert.isNull(MountGate.pendingMount);
        assert.equal(PageCodeRetry.entries.size, 0);

        scheduleAction();
        clock.tick(5000);

        sinon.assert.notCalled(mount);
        sinon.assert.notCalled(executeActionStub);
        sinon.assert.calledOnce(warnStub);
      });

      it("isn't when a bundle fetched again can't run", async () => {
        await loadPage("rrr");
        failBundle("rrr");
        clock.tick(1000);

        const script = bundleScript("rrr");

        assertRaisedLater(
          () => script.onload(),
          HologramRuntimeError,
          `Failed to run script: ${bundlePath("rrr")}`,
        );

        clock.tick(60_000);

        assert.isNull(MountGate.pendingMount);
        assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
        assert.equal(bundleScript("rrr"), script);
      });
    });
  });
});
