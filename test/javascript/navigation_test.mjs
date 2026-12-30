"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  ownUrl,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import {
  assignedUrls,
  bundleScript,
  fetchPageStub,
  payloadFor,
  redirectTo,
  registerPageLoadHooks,
  removeBundleScripts,
  seedCurrentPage,
} from "./support/page_payloads.mjs";

import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import AwaitedReplies from "../../assets/js/awaited_replies.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountData from "../../assets/js/mount_data.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageTransition from "../../assets/js/page_transition.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Type from "../../assets/js/type.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

describe("Navigation", () => {
  let originalCount, originalHistoryId, originalPagePath;

  // The page a test starts with stands under the address bar's URL.
  beforeEach(() => {
    originalCount = Navigation.count;
    originalHistoryId = BackForward.historyId;
    originalPagePath = BackForward.pagePath;

    BackForward.isPageAtLocation = true;
    BackForward.pageUrl = ownUrl();
  });

  // A script a test requested keeps its path, which a later test marking the script failed would
  // report the failure with.
  afterEach(() => {
    Navigation.count = originalCount;

    BackForward.historyId = originalHistoryId;
    BackForward.isPageAtLocation = false;
    BackForward.pagePath = originalPagePath;
    BackForward.pageUrl = null;

    ScriptRegistry.paths.clear();
  });

  // A page a test shows is never mounted, so what its mount would have taken in is dropped here,
  // with the page's markup.
  afterEach(() => {
    PageTransition.isPageOnItsWay = false;
    PageTransition.isPageShown = false;
    PageTransition.loadingPageModule = null;

    LiveReload.requestedPageDigests = new Map();
    MountData.drop();
    PageCode.chunkDigests.clear();

    document.body.replaceChildren();
  });

  registerPageLoadHooks();

  describe("begin() and isTakenOver()", () => {
    it("a navigation is taken over once another begins, not before", () => {
      const navigation = Navigation.begin();
      assert.isFalse(Navigation.isTakenOver(navigation));

      const laterNavigation = Navigation.begin();
      assert.isTrue(Navigation.isTakenOver(navigation));
      assert.isFalse(Navigation.isTakenOver(laterNavigation));
    });
  });

  describe("followCommandRedirect()", () => {
    const pageRedirect = redirectTo("/target");

    let loadNewPageStub, navigation;

    beforeEach(() => {
      PageEpochs.domEpoch = 3;
      PageEpochs.registryEpoch = 3;

      navigation = Navigation.count;

      loadNewPageStub = sinon.stub(Navigation, "loadNewPage");
    });

    afterEach(() => {
      loadNewPageStub.restore();
      Hologram.dataLayer = null;
    });

    it("fetches the page the redirect names once and loads it under the redirect's path", async () => {
      const payload = {type: "page"};

      fetchPageStub.callsFake((onSuccess, _onNotPage) => onSuccess(payload));

      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);

      sinon.assert.calledOnce(fetchPageStub);

      assert.equal(fetchPageStub.firstCall.args[2].pagePath, "/target");

      sinon.assert.calledOnceWithExactly(
        loadNewPageStub,
        "/target",
        payload,
        1,
        null,
      );

      assert.deepStrictEqual(assignedUrls, []);
    });

    it("hands a target that names no page to the browser", async () => {
      await Navigation.followCommandRedirect(
        {to: "https://example.com/x", type: "redirect"},
        3,
        navigation,
      );

      assert.deepStrictEqual(assignedUrls, ["https://example.com/x"]);
      sinon.assert.notCalled(fetchPageStub);
    });

    it("does nothing once the page the command belongs to is left", async () => {
      PageEpochs.registryEpoch = 4;

      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);

      assert.equal(Navigation.count, navigation);
      sinon.assert.notCalled(fetchPageStub);
      assert.deepStrictEqual(assignedUrls, []);
    });

    it("does nothing when a navigation began since the command was sent", async () => {
      Navigation.begin();

      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);

      assert.equal(Navigation.count, navigation + 1);
      sinon.assert.notCalled(fetchPageStub);
      assert.deepStrictEqual(assignedUrls, []);
    });

    // Two commands sent by a double click, each redirected.
    it("counts as a navigation, so a second redirect of the same moment is dropped", async () => {
      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);
      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);

      assert.equal(Navigation.count, navigation + 1);
      sinon.assert.calledOnce(fetchPageStub);
    });

    it("gives way to a navigation begun while the page is fetched", async () => {
      let onPage;

      fetchPageStub.callsFake((onSuccess, _onNotPage) => {
        onPage = onSuccess;
      });

      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);

      Navigation.begin();
      onPage({type: "page"});

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("loads the target afresh with no fetch in a tab the server stopped serving", async () => {
      Hologram.dataLayer = {saved: async () => null, stopped: () => true};

      await Navigation.followCommandRedirect(pageRedirect, 3, navigation);

      assert.deepStrictEqual(assignedUrls, ["/target"]);
      sinon.assert.notCalled(fetchPageStub);
    });
  });

  describe("goTo()", () => {
    const module7 = Type.alias("Hologram.Test.Fixtures.Module7");
    const pagePath = "/hologram-test-fixtures-module7";

    let loadNewPageStub;

    beforeEach(() => {
      loadNewPageStub = sinon.stub(Navigation, "loadNewPage");
    });

    afterEach(() => {
      loadNewPageStub.restore();
      Hologram.dataLayer = null;
      App.subscriptionReceiptRegistry.releaseClaims();
    });

    it("begins a navigation and fetches the page", async () => {
      const count = Navigation.count;

      await Navigation.goTo(module7);

      assert.equal(Navigation.count, count + 1);
      sinon.assert.calledOnce(fetchPageStub);
      assert.equal(fetchPageStub.firstCall.args[2].pagePath, pagePath);
    });

    it("loads the page the server answers with, under its path", async () => {
      const payload = {type: "page"};

      await Navigation.goTo(module7);
      fetchPageStub.firstCall.args[0](payload);

      sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
    });

    it("loads the page afresh when the answer isn't a page", async () => {
      await Navigation.goTo(module7);
      fetchPageStub.firstCall.args[1]();
      await waitForEventLoop();

      assert.deepStrictEqual(assignedUrls, [pagePath]);
      sinon.assert.notCalled(loadNewPageStub);
    });

    it("drops a page answered after a later navigation and lets go of its claim", async () => {
      const claim = App.subscriptionReceiptRegistry.claim();

      await Navigation.goTo(module7);
      Navigation.begin();
      fetchPageStub.firstCall.args[0]({claimedSubReceipts: claim});

      sinon.assert.notCalled(loadNewPageStub);
      assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
    });

    it("drops an answer that isn't a page after a later navigation", async () => {
      const loadAfreshStub = sinon.stub(Navigation, "loadAfresh");

      try {
        await Navigation.goTo(module7);
        Navigation.begin();
        fetchPageStub.firstCall.args[1]();

        sinon.assert.notCalled(loadAfreshStub);
      } finally {
        loadAfreshStub.restore();
      }
    });

    it("loads the page afresh without a fetch in a tab the server stopped serving", async () => {
      Hologram.dataLayer = {saved: async () => null, stopped: () => true};

      await Navigation.goTo(module7);

      assert.deepStrictEqual(assignedUrls, [pagePath]);
      sinon.assert.notCalled(fetchPageStub);
    });
  });

  describe("isStopped()", () => {
    afterEach(() => {
      Hologram.dataLayer = null;
    });

    it("is false with no data layer", () => {
      assert.isFalse(Navigation.isStopped());
    });

    it("is what the data layer says otherwise", () => {
      const stopped = sinon.stub().returns(false);
      Hologram.dataLayer = {stopped};

      assert.isFalse(Navigation.isStopped());

      stopped.returns(true);
      assert.isTrue(Navigation.isStopped());
    });
  });

  // The case of a navigation begun while the store is awaited is covered in loadNewPage() below.
  describe("loadAfresh()", () => {
    it("reloads the entry as it stands when given no path", async () => {
      const reloadStub = sinon.stub(BrowserLocation, "reload");

      try {
        await Navigation.loadAfresh(Navigation.begin(), null);

        sinon.assert.calledOnce(reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
      } finally {
        reloadStub.restore();
      }
    });
  });

  describe("loadNewPage()", () => {
    // A page the client cannot ask for is one only the browser can reach.
    it("hands a redirect target that names no page to the browser", async () => {
      await Navigation.loadNewPage("/clicked", {
        to: "https://example.com/x",
        type: "redirect",
      });

      assert.deepStrictEqual(assignedUrls, ["https://example.com/x"]);
      sinon.assert.notCalled(fetchPageStub);
    });

    it("tells a redirect hop's fetch when a later navigation takes over", async () => {
      await Navigation.loadNewPage("/clicked", redirectTo("/target"));

      const [, , {isTakenOver}] = fetchPageStub.firstCall.args;
      assert.isFalse(isTakenOver());

      Navigation.begin();
      assert.isTrue(isTakenOver());
    });

    // The server reads such a target as a path, which a route with a param can match.
    it("refuses a disguised javascript: redirect target whose hop finds no page", async () => {
      fetchPageStub.callsFake((_onSuccess, onNotPage) => onNotPage());

      const unhandledRejections = [];
      const onUnhandledRejection = (reason) => unhandledRejections.push(reason);

      process.on("unhandledRejection", onUnhandledRejection);

      try {
        await Navigation.loadNewPage(
          "/clicked",
          redirectTo("java\tscript:alert(1)"),
        );

        await waitForEventLoop();
      } finally {
        process.off("unhandledRejection", onUnhandledRejection);
      }

      sinon.assert.calledOnce(fetchPageStub);
      assert.deepStrictEqual(assignedUrls, []);

      // Mocha emits a rejection it sees once more, so the same error can come twice.
      const errors = [...new Set(unhandledRejections)];

      assert.equal(errors.length, 1);
      assert.instanceOf(errors[0], HologramRuntimeError);
      assert.equal(errors[0].message, "can't navigate to a javascript: URL");
    });

    // The hop was asked for before the server stopped serving the tab, and answered after.
    it("waits for the store before handing over a redirect hop that names no page in a tab stopped meanwhile", async () => {
      let notPage, record;

      fetchPageStub.callsFake((_onSuccess, onNotPage) => {
        notPage = onNotPage;
      });

      await Navigation.loadNewPage("/clicked", redirectTo("/target"));

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
        stopped: () => true,
      };

      try {
        notPage();

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, ["/target"]);
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // Going back or forward, or another click, while the redirect's target was being fetched.
    it("lets go of the claim of a redirect target a later navigation took over from", async () => {
      let success;

      fetchPageStub.callsFake((onSuccess, _onNotPage) => {
        success = onSuccess;
      });

      await Navigation.loadNewPage("/clicked", redirectTo("/target"));

      Navigation.count += 1;

      const claim = App.subscriptionReceiptRegistry.claim();

      try {
        await success({claimedSubReceipts: claim, type: "page"});

        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      } finally {
        App.subscriptionReceiptRegistry.releaseClaims();
      }
    });

    // A response a page's middleware wrote itself, or a target outside the app.
    describe("an answer only the browser can show", () => {
      const sectionUrl = () =>
        `${window.location.pathname}${window.location.search}#section`;

      let notPage, pushStateStub, record, reloadStub, replaceLocationStub;
      let replaceStateStub;

      beforeEach(() => {
        fetchPageStub.callsFake((_onSuccess, onNotPage) => {
          notPage = onNotPage;
        });

        pushStateStub = sinon.stub(history, "pushState");
        reloadStub = sinon.stub(BrowserLocation, "reload");
        replaceLocationStub = sinon.stub(BrowserLocation, "replace");
        replaceStateStub = sinon.stub(history, "replaceState");

        Hologram.dataLayer = {
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => false,
        };
      });

      afterEach(() => {
        Hologram.dataLayer = null;
        replaceStateStub.restore();
        replaceLocationStub.restore();
        reloadStub.restore();
        pushStateStub.restore();
      });

      it("waits for the store before leaving for a hop that names no page", async () => {
        await Navigation.loadNewPage("/clicked", redirectTo("/target"));

        notPage();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, ["/target"]);
      });

      it("waits for the store before leaving for a target outside the app", async () => {
        const loading = Navigation.loadNewPage("/clicked", {
          to: "https://example.com/x",
          type: "redirect",
        });

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, ["https://example.com/x"]);
      });

      it("waits for the store before loading a page whose held code a live reload replaced", async () => {
        const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");

        globalThis.Hologram.config.liveReload = true;
        LiveReload.recordPageBundle(module7, "old");

        try {
          const loading = Navigation.loadNewPage("/target", payloadFor("new"));

          await waitForEventLoop();

          assert.deepStrictEqual(assignedUrls, []);

          record();
          await loading;

          assert.deepStrictEqual(assignedUrls, ["/target"]);
        } finally {
          globalThis.Hologram.config.liveReload = false;
          LiveReload.pageBundleDigests = new Map();
          LiveReload.requestedPageDigests = new Map();
          LiveReload.releasedPages = new Set();
        }
      });

      it("stays when a navigation begins while the store is awaited", async () => {
        await Navigation.loadNewPage("/clicked", redirectTo("/target"));

        notPage();
        await waitForEventLoop();

        Navigation.count += 1;

        record();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);
      });

      // An assign to it would only jump within the document and leave this page up.
      it("loads a target a #fragment away from the address bar in a new entry", async () => {
        const url = sectionUrl();

        await Navigation.loadNewPage("/clicked", redirectTo(url));

        notPage();
        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(pushStateStub, null, null, url);
        sinon.assert.calledOnce(reloadStub);
        sinon.assert.callOrder(pushStateStub, reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
      });

      // The browser treats a URL ending in # as a jump as well.
      it("loads a target with an empty fragment in a new entry", async () => {
        const url = `${window.location.pathname}${window.location.search}#`;

        await Navigation.loadNewPage("/clicked", redirectTo(url));

        notPage();
        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(pushStateStub, null, null, url);
        sinon.assert.calledOnce(reloadStub);
        sinon.assert.callOrder(pushStateStub, reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
      });

      it("loads a target a #fragment away in place of the entry it was meant for", async () => {
        const url = sectionUrl();

        await Navigation.loadNewPage(
          "/entry",
          redirectTo(url),
          0,
          "history-entry-fragment",
        );

        notPage();
        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          history.state,
          null,
          url,
        );

        sinon.assert.calledOnce(reloadStub);
        sinon.assert.callOrder(replaceStateStub, reloadStub);
        sinon.assert.notCalled(pushStateStub);
        sinon.assert.notCalled(replaceLocationStub);
      });

      it("assigns the address bar's own URL when it carries no fragment", async () => {
        const url = `${window.location.pathname}${window.location.search}`;

        await Navigation.loadNewPage("/clicked", redirectTo(url));

        notPage();
        record();
        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, [url]);
        sinon.assert.notCalled(pushStateStub);
        sinon.assert.notCalled(reloadStub);
      });
    });

    it("follows a redirect by asking for the page at its target", async () => {
      await Navigation.loadNewPage("/clicked", redirectTo("/target?x=1"));

      sinon.assert.calledOnce(fetchPageStub);
      assert.equal(fetchPageStub.firstCall.args[2].pagePath, "/target?x=1");
    });

    // A redirect can point at a page that redirects again, and a cycle would otherwise fetch
    // forever without anything to show for it.
    it("gives up after too many redirect hops", async () => {
      fetchPageStub.callsFake((onSuccess, _onNotPage) =>
        onSuccess(redirectTo("/loop")),
      );

      let thrownError = null;

      try {
        await Navigation.loadNewPage("/clicked", redirectTo("/loop"));
      } catch (error) {
        thrownError = error;
      }

      assert.match(thrownError?.message ?? "", /Too many redirects/);
      assert.isAtMost(fetchPageStub.callCount, 10);
    });

    describe("the snapshot of the page being left", () => {
      let consoleErrorStub,
        originalAssetManifest,
        originalHistoryId,
        pageModuleStub,
        serializeStub;

      beforeEach(() => {
        originalAssetManifest = globalThis.Hologram.assetManifest;

        // The tests have no OPFS, whose write fails and is logged.
        consoleErrorStub = sinon.stub(console, "error");

        // A page is on screen, under an entry of its own, so leaving it saves it.
        pageModuleStub = sinon
          .stub(MountedPage, "module")
          .returns(Type.atom("Elixir.Hologram.Test.Fixtures.PageLeft"));

        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-left-page";

        globalThis.Hologram.assetManifest = {
          "hologram/data-model.js": "/hologram/data-model-def.js",
          "hologram/runtime.js": "/hologram/runtime-abc.js",
        };

        window.requestAnimationFrame = () => {};
        serializeStub = sinon
          .stub(Serializer, "serialize")
          .returns("serialized");
      });

      afterEach(() => {
        globalThis.Hologram.assetManifest = originalAssetManifest;
        BackForward.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        pageModuleStub.restore();
        serializeStub.restore();
        consoleErrorStub.restore();
        removeBundleScripts();
        clearIdentityTracker();
        PageUser.identityPeriod = null;
      });

      it("is stamped with the identity its page was put on screen for", async () => {
        IdentityTracker.init("1.tag-1");
        PageUser.identityPeriod = IdentityTracker.period;

        await Navigation.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.equal(snapshot.identityPeriod, IdentityTracker.period);
        assert.equal(snapshot.identityTag, "1.tag-1");
      });

      // A logout on the page leaves it holding what both identities put in it, so no document may
      // restore it.
      it("is stamped with no identity tag when the identity changed since its page was put on screen", async () => {
        IdentityTracker.init("1.tag-1");
        const pagePeriod = IdentityTracker.period;
        PageUser.identityPeriod = pagePeriod;
        IdentityTracker.observe("2.tag-2");

        await Navigation.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.equal(snapshot.identityPeriod, pagePeriod);
        assert.isNull(snapshot.identityTag);
      });

      it("is stamped with the code it was taken with", async () => {
        const originalChunksDigest = globalThis.Hologram.chunksDigest;
        globalThis.Hologram.chunksDigest = "ghi";

        try {
          await Navigation.loadNewPage("/target", payloadFor("new"));
        } finally {
          globalThis.Hologram.chunksDigest = originalChunksDigest;
        }

        const snapshot = serializeStub.firstCall.args[0];

        // No page is mounted in these tests, so the tab holds no bundle for one.
        assert.isNull(snapshot.pageDigest);
        assert.equal(snapshot.runtimeDigest, "abc");
        assert.equal(snapshot.dataModelBundleDigest, "def");
        assert.equal(snapshot.chunksDigest, "ghi");
      });

      it("is stamped with no runtime, data model or chunks digest when the boot data names none", async () => {
        const originalChunksDigest = globalThis.Hologram.chunksDigest;
        globalThis.Hologram.assetManifest = {};
        delete globalThis.Hologram.chunksDigest;

        try {
          await Navigation.loadNewPage("/target", payloadFor("new"));
        } finally {
          globalThis.Hologram.chunksDigest = originalChunksDigest;
        }

        const snapshot = serializeStub.firstCall.args[0];

        assert.isNull(snapshot.runtimeDigest);
        assert.isNull(snapshot.dataModelBundleDigest);
        assert.isNull(snapshot.chunksDigest);
      });

      // The state a snapshot holds can carry values of struct types whose protocol implementations
      // only chunks have, so the snapshot names the chunks to load before it is restored.
      it("names the chunks the tab has loaded", async () => {
        PageCode.requestChunks(["SNAPSHOT1", "SNAPSHOT2", "SNAPSHOT3"]);

        ScriptRegistry.statuses.set("SNAPSHOT1", "loaded");
        ScriptRegistry.statuses.set("SNAPSHOT2", "failed");

        await Navigation.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.chunkDigests, ["SNAPSHOT1"]);
      });

      // A document loaded later has no other way to get back the numbers the page was showing.
      it("holds the counts the data layer says the page is showing", async () => {
        const carriedCounts = [["App.Page/total/", 42, ["App.Task"]]];

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => carriedCounts,
          saved: async () => null,
          stopped: () => false,
        };

        try {
          await Navigation.loadNewPage("/target", payloadFor("new"));
        } finally {
          Hologram.dataLayer = null;
        }

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.carriedCounts, carriedCounts);
      });

      it("holds the answers the data layer says the page is showing", async () => {
        const lazyAnswers = [["c1/App.Page/total", {count: 42, key: "{}"}]];

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => lazyAnswers,
          pageCounts: () => [],
          saved: async () => null,
          stopped: () => false,
        };

        try {
          await Navigation.loadNewPage("/target", payloadFor("new"));
        } finally {
          Hologram.dataLayer = null;
        }

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.lazyAnswers, lazyAnswers);
      });

      it("holds no answers in a build with no data layer", async () => {
        await Navigation.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.lazyAnswers, []);
      });

      it("holds no counts in a build with no data layer", async () => {
        await Navigation.loadNewPage("/target", payloadFor("new"));

        const snapshot = serializeStub.firstCall.args[0];

        assert.deepStrictEqual(snapshot.carriedCounts, []);
      });
    });

    describe("a page whose code the tab holds from an earlier visit", () => {
      const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");

      let requestAnimationFrameSpy;

      beforeEach(() => {
        globalThis.Hologram.config.liveReload = true;

        // The frame's work is the in-app navigation. Not running it keeps these tests about
        // whether it was scheduled at all.
        requestAnimationFrameSpy = sinon.spy();
        window.requestAnimationFrame = requestAnimationFrameSpy;
      });

      afterEach(() => {
        globalThis.Hologram.config.liveReload = false;
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();
        delete window.requestAnimationFrame;
      });

      it("is handed to the browser when the server has rebuilt it since", async () => {
        LiveReload.recordPageBundle(module7, "old");

        await Navigation.loadNewPage("/target", payloadFor("new"));

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        sinon.assert.notCalled(requestAnimationFrameSpy);
      });

      it("is shown in the app when its code is current", async () => {
        LiveReload.recordPageBundle(module7, "same");

        await Navigation.loadNewPage("/target", payloadFor("same"));

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledOnce(requestAnimationFrameSpy);
      });

      it("is shown in the app where live reload does not run", async () => {
        globalThis.Hologram.config.liveReload = false;
        LiveReload.recordPageBundle(module7, "old");

        await Navigation.loadNewPage("/target", payloadFor("new"));

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledOnce(requestAnimationFrameSpy);
      });
    });

    // The browser went back or forward to an entry whose snapshot cannot be restored, so the
    // entry's page comes from the server instead. The entry exists already: the page is shown in
    // its place, and whatever is handed to the browser replaces it rather than adding one.
    describe("a page loaded into the history entry the browser went to", () => {
      const module7 = Type.atom("Elixir.Hologram.Test.Fixtures.Module7");

      let pushStateStub, reloadStub, replaceLocationStub, replaceStateStub;

      beforeEach(() => {
        window.requestAnimationFrame = (callback) => callback();
        seedCurrentPage();

        pushStateStub = sinon.stub(history, "pushState");
        replaceStateStub = sinon.stub(history, "replaceState");
        reloadStub = sinon.stub(BrowserLocation, "reload");
        replaceLocationStub = sinon.stub(BrowserLocation, "replace");
      });

      afterEach(() => {
        replaceLocationStub.restore();
        reloadStub.restore();
        replaceStateStub.restore();
        pushStateStub.restore();

        globalThis.Hologram.config.liveReload = false;
        LiveReload.pageBundleDigests = new Map();
        LiveReload.requestedPageDigests = new Map();
        LiveReload.releasedPages = new Set();

        delete window.requestAnimationFrame;
        PageRender.virtualDocument = null;
        removeBundleScripts();
      });

      it("follows a redirect into the same entry", async () => {
        let showRedirectTarget;

        fetchPageStub.callsFake((onSuccess, _onNotPage) => {
          showRedirectTarget = onSuccess;
          return null;
        });

        await Navigation.loadNewPage(
          "/entry",
          redirectTo("/target"),
          0,
          "history-entry-1",
        );

        const loadNewPageStub = sinon.stub(Navigation, "loadNewPage");
        const nextPayload = payloadFor("entry-1");

        try {
          showRedirectTarget(nextPayload);

          sinon.assert.calledOnceWithExactly(
            loadNewPageStub,
            "/target",
            nextPayload,
            1,
            "history-entry-1",
          );
        } finally {
          loadNewPageStub.restore();
        }
      });

      it("is handed to the browser in place of the entry when the tab holds its code in an older version", async () => {
        globalThis.Hologram.config.liveReload = true;
        LiveReload.recordPageBundle(module7, "old");

        await Navigation.loadNewPage(
          "/entry",
          payloadFor("new"),
          0,
          "history-entry-2",
        );

        sinon.assert.calledOnceWithExactly(replaceLocationStub, "/entry");
        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.notCalled(replaceStateStub);
      });

      it("is handed to the browser in place of the entry when it redirects to a target that names no page", async () => {
        await Navigation.loadNewPage(
          "/entry",
          {to: "https://example.com/x", type: "redirect"},
          0,
          "history-entry-3",
        );

        sinon.assert.calledOnceWithExactly(
          replaceLocationStub,
          "https://example.com/x",
        );

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is shown in the entry, and no entry is added", async () => {
        await Navigation.loadNewPage(
          "/entry",
          payloadFor("entry-4"),
          0,
          "history-entry-4",
        );

        sinon.assert.calledOnceWithExactly(
          replaceStateStub,
          "history-entry-4",
          null,
          "/entry",
        );

        sinon.assert.notCalled(pushStateStub);
        assert.isNotNull(bundleScript("entry-4"));
      });

      // The page on screen counts as left, so it can't stay when the entry's page can't be had.
      describe("when the page can't be had", () => {
        const requestError = new Error("Failed to fetch");

        const load = async (pagePath, payload, historyEntryId) => {
          try {
            await Navigation.loadNewPage(pagePath, payload, 0, historyEntryId);
          } catch (error) {
            return error;
          } finally {
            await waitForEventLoop();
          }

          return null;
        };

        afterEach(() => {
          PageEpochs.deadEpochs.clear();
        });

        it("loads the entry's own path in the entry when a redirect's first hop fails", async () => {
          fetchPageStub.rejects(requestError);

          const error = await load(
            "/entry",
            redirectTo("/target"),
            "history-entry-5",
          );

          assert.strictEqual(error, requestError);
          sinon.assert.calledOnceWithExactly(replaceLocationStub, "/entry");
          sinon.assert.notCalled(reloadStub);
          assert.deepStrictEqual(assignedUrls, []);
          assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
        });

        it("loads the last path asked for in the entry when the hop limit is reached", async () => {
          let hopCount = 0;

          fetchPageStub.callsFake((onSuccess, _onNotPage) => {
            hopCount += 1;

            return onSuccess(redirectTo(`/hop-${hopCount + 1}`));
          });

          const error = await load(
            "/entry",
            redirectTo("/hop-1"),
            "history-entry-6",
          );

          assert.match(error?.message ?? "", /Too many redirects/);

          sinon.assert.calledOnceWithExactly(
            replaceLocationStub,
            `/hop-${hopCount}`,
          );

          sinon.assert.notCalled(reloadStub);
          assert.deepStrictEqual(assignedUrls, []);
        });

        it("changes nothing when a later navigation began meanwhile", async () => {
          fetchPageStub.callsFake(() => {
            Navigation.begin();

            return Promise.reject(requestError);
          });

          const error = await load(
            "/entry",
            redirectTo("/target"),
            "history-entry-7",
          );

          assert.strictEqual(error, requestError);
          sinon.assert.notCalled(replaceLocationStub);
          sinon.assert.notCalled(reloadStub);
          assert.isFalse(PageEpochs.deadEpochs.has(PageEpochs.latest()));
        });

        it("only rejects when the page was meant for a new entry", async () => {
          fetchPageStub.rejects(requestError);

          const error = await load("/clicked", redirectTo("/target"), null);

          assert.strictEqual(error, requestError);
          sinon.assert.notCalled(replaceLocationStub);
          sinon.assert.notCalled(reloadStub);
          assert.deepStrictEqual(assignedUrls, []);
          assert.isFalse(PageEpochs.deadEpochs.has(PageEpochs.latest()));
        });
      });
    });

    // The next page would run the same code the server can no longer serve.
    describe("a page for a tab the server stopped serving", () => {
      let frames, record, replaceLocationStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        replaceLocationStub = sinon.stub(BrowserLocation, "replace");

        Hologram.dataLayer = {
          saved: () =>
            new Promise((resolve) => {
              record = resolve;
            }),
          stopped: () => true,
        };
      });

      afterEach(() => {
        replaceLocationStub.restore();
        delete window.requestAnimationFrame;
        Hologram.dataLayer = null;
        removeBundleScripts();
      });

      it("is handed to the browser once what the person wrote is saved", async () => {
        const loading = Navigation.loadNewPage(
          "/target",
          payloadFor("stopped-1"),
        );

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, []);

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        assert.deepStrictEqual(frames, []);
        assert.isNull(bundleScript("stopped-1"));
      });

      // The address bar shows the entry's URL already, and a replace to it would only jump within
      // the document when the URL has a fragment.
      it("reloads the entry the browser went to when it was meant for one", async () => {
        const reloading = sinon.stub(BrowserLocation, "reload");
        const writingEntry = sinon.stub(history, "replaceState");
        const entryPath = window.location.pathname + window.location.search;

        try {
          const loading = Navigation.loadNewPage(
            entryPath,
            payloadFor("stopped-2"),
            0,
            "history-entry-stopped",
          );

          record();
          await loading;

          sinon.assert.calledOnce(reloading);
          sinon.assert.notCalled(replaceLocationStub);
          assert.deepStrictEqual(assignedUrls, []);
        } finally {
          writingEntry.restore();
          reloading.restore();
        }
      });

      // The path of an entry asked for again carries its fragment, and a replace to it would only
      // jump within the document.
      it("reloads the entry the browser went to when its URL has a fragment", async () => {
        const reloading = sinon.stub(BrowserLocation, "reload");
        const writingEntry = sinon.stub(history, "replaceState");
        const entryPath = window.location.pathname + window.location.search;

        try {
          const loading = Navigation.loadNewPage(
            `${entryPath}#section`,
            payloadFor("stopped-7"),
            0,
            "history-entry-stopped",
          );

          record();
          await loading;

          sinon.assert.calledOnceWithExactly(
            writingEntry,
            history.state,
            null,
            `${entryPath}#section`,
          );

          sinon.assert.calledOnce(reloading);
          sinon.assert.callOrder(writingEntry, reloading);
          sinon.assert.notCalled(replaceLocationStub);
        } finally {
          writingEntry.restore();
          reloading.restore();
        }
      });

      // The entry's page redirected, and the hop's answer arrived once the tab was stopped. Asking
      // for the entry's URL again could redirect elsewhere, so the browser goes where the server
      // sent it, in place of the entry.
      it("puts the page a redirect led to in place of the entry the browser went to", async () => {
        const reloading = sinon.stub(BrowserLocation, "reload");

        try {
          const loading = Navigation.loadNewPage(
            "/redirected-to",
            payloadFor("stopped-6"),
            1,
            "history-entry-stopped",
          );

          record();
          await loading;

          sinon.assert.calledOnceWithExactly(
            replaceLocationStub,
            "/redirected-to",
          );

          sinon.assert.notCalled(reloading);
          assert.deepStrictEqual(assignedUrls, []);
        } finally {
          reloading.restore();
        }
      });

      // Loaded afresh either way, and only once what the person wrote is in the store.
      it("waits for the store when the page was also described for another identity", async () => {
        IdentityTracker.init("1.tag-1");

        try {
          const identityPeriod = IdentityTracker.period;
          IdentityTracker.observe("2.tag-2");

          const loading = Navigation.loadNewPage("/target", {
            ...payloadFor("stopped-4"),
            identityPeriod,
          });

          await waitForEventLoop();

          assert.deepStrictEqual(assignedUrls, []);

          record();
          await loading;

          assert.deepStrictEqual(assignedUrls, ["/target"]);
        } finally {
          clearIdentityTracker();
        }
      });

      // Handed over as it was asked for: the server follows its own redirect.
      it("is handed to the browser when it is a redirect", async () => {
        const loading = Navigation.loadNewPage(
          "/clicked",
          redirectTo("/target"),
        );

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, ["/clicked"]);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is not handed over when another navigation took over while saving", async () => {
        const loading = Navigation.loadNewPage(
          "/first",
          payloadFor("stopped-3"),
        );

        await waitForEventLoop();

        Navigation.count += 1;

        record();
        await loading;

        assert.deepStrictEqual(assignedUrls, []);
      });

      // The stop can arrive while the snapshot is saved or the frame is awaited.
      it("is handed to the browser when the stop arrives before the frame that shows it", async () => {
        const stopped = sinon.stub().returns(false);

        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: async () => null,
          stopped,
        };

        await Navigation.loadNewPage("/target", payloadFor("stopped-5"));

        stopped.returns(true);
        frames[0]();

        await waitForEventLoop();

        assert.deepStrictEqual(assignedUrls, ["/target"]);
        assert.isNull(bundleScript("stopped-5"));
      });

      it("is shown as usual in a tab the server serves", async () => {
        Hologram.dataLayer = {
          actorKeyChanges: () => 0,
          pageAnswers: () => [],
          pageCounts: () => [],
          saved: async () => null,
          stopped: () => false,
        };

        await Navigation.loadNewPage("/target", payloadFor("served-1"));

        assert.deepStrictEqual(assignedUrls, []);
        assert.equal(frames.length, 1);
      });
    });

    // A prefetch kept across a logout, or a response read before one.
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

      const staleTo = (payload) => {
        const identityPeriod = IdentityTracker.period;
        IdentityTracker.observe("2.tag-2");

        return {
          ...payload,
          identityPeriod: identityPeriod,
        };
      };

      // A full load would be visible in the middle of an in-app navigation.
      it("is asked for again in the document", async () => {
        await Navigation.loadNewPage("/target", staleTo(payloadFor("stale-1")));

        sinon.assert.calledOnce(fetchPageStub);
        assert.equal(fetchPageStub.firstCall.args[2].pagePath, "/target");
        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.notCalled(reloadStub);
        assert.deepStrictEqual(frames, []);
        assert.isNull(bundleScript("stale-1"));
      });

      // Asked again before that, it would get the same stale answer while a cookie catches up.
      it("is asked for once the server has said who is signed in", async () => {
        let settle;

        settlingStub.returns(
          new Promise((resolve) => {
            settle = resolve;
          }),
        );

        const loading = Navigation.loadNewPage(
          "/target",
          staleTo(payloadFor("stale-8")),
        );

        await Promise.resolve();
        sinon.assert.notCalled(fetchPageStub);

        settle();
        await loading;

        sinon.assert.calledOnce(fetchPageStub);
      });

      it("isn't asked for when a later navigation took over meanwhile", async () => {
        let settle;

        settlingStub.returns(
          new Promise((resolve) => {
            settle = resolve;
          }),
        );

        const claim = App.subscriptionReceiptRegistry.claim();

        const loading = Navigation.loadNewPage(
          "/target",
          staleTo({...payloadFor("stale-9"), claimedSubReceipts: claim}),
        );

        Navigation.count += 1;

        settle();
        await loading;

        sinon.assert.notCalled(fetchPageStub);
        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      });

      // The identity can change while the page being left is saved or the frame is awaited.
      describe("when the identity changes before its frame", () => {
        beforeEach(async () => {
          await Navigation.loadNewPage("/target", {
            ...payloadFor("stale-10"),
            identityPeriod: IdentityTracker.period,
          });

          IdentityTracker.observe("2.tag-2");

          frames.splice(0).forEach((frame) => frame());

          await Promise.resolve();
        });

        it("is asked for again", () => {
          sinon.assert.calledOnce(fetchPageStub);
          assert.equal(fetchPageStub.firstCall.args[2].pagePath, "/target");
        });

        it("adds no history entry", () => {
          sinon.assert.notCalled(pushStateStub);
        });

        it("puts nothing on screen", () => {
          assert.isNull(bundleScript("stale-10"));
        });
      });

      it("shows the page the server answers with for the identity that lasts", async () => {
        seedCurrentPage();

        await Navigation.loadNewPage("/target", staleTo(payloadFor("stale-2")));

        const onSuccess = fetchPageStub.firstCall.args[0];

        await onSuccess({
          ...payloadFor("fresh-2", "fresh content"),
          identityPeriod: IdentityTracker.period,
        });

        try {
          frames.splice(0).forEach((frame) => frame());

          assert.include(document.body.textContent, "fresh content");
          assert.deepStrictEqual(assignedUrls, []);
        } finally {
          PageRender.virtualDocument = null;
        }
      });

      it("is asked for again for the entry the browser went to", async () => {
        await Navigation.loadNewPage(
          "/entry",
          staleTo(payloadFor("stale-3")),
          0,
          "history-entry-stale",
        );

        sinon.assert.calledOnce(fetchPageStub);
        sinon.assert.notCalled(reloadStub);
        assert.deepStrictEqual(assignedUrls, []);
        assert.deepStrictEqual(frames, []);
      });

      // Nothing awaits the request made in the frame, so its failure surfaces as an unhandled
      // rejection.
      it("is loaded afresh in the entry the browser went to when the request made in its frame fails", async () => {
        const requestError = new Error("Failed to fetch");
        const replaceLocationStub = sinon.stub(BrowserLocation, "replace");
        const unhandledRejections = [];
        const onUnhandledRejection = (reason) =>
          unhandledRejections.push(reason);

        process.on("unhandledRejection", onUnhandledRejection);

        try {
          await Navigation.loadNewPage(
            "/entry",
            {
              ...payloadFor("stale-12"),
              identityPeriod: IdentityTracker.period,
            },
            0,
            "history-entry-stale",
          );

          IdentityTracker.observe("2.tag-2");
          fetchPageStub.rejects(requestError);

          frames.splice(0).forEach((frame) => frame());

          await waitForEventLoop();

          sinon.assert.calledOnce(fetchPageStub);
          sinon.assert.calledOnceWithExactly(replaceLocationStub, "/entry");
          assert.deepStrictEqual(assignedUrls, []);
          assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));

          // Mocha emits a rejection it sees once more, so the same error can come twice.
          assert.deepStrictEqual(
            [...new Set(unhandledRejections)],
            [requestError],
          );
        } finally {
          process.off("unhandledRejection", onUnhandledRejection);
          replaceLocationStub.restore();
          PageEpochs.deadEpochs.clear();
        }
      });

      // Where it led was the server's answer for the previous identity.
      it("asks at the address it answered rather than following a kept redirect", async () => {
        seedCurrentPage();

        await Navigation.loadNewPage(
          "/clicked",
          staleTo(redirectTo("/target")),
        );

        sinon.assert.calledOnce(fetchPageStub);
        assert.equal(fetchPageStub.firstCall.args[2].pagePath, "/clicked");
        assert.deepStrictEqual(assignedUrls, []);

        await fetchPageStub.firstCall.args[0]({
          ...payloadFor("stale-11"),
          identityPeriod: IdentityTracker.period,
        });

        frames.splice(0).forEach((frame) => frame());

        sinon.assert.calledWith(
          pushStateStub,
          sinon.match.any,
          null,
          "/clicked",
        );

        PageRender.virtualDocument = null;
      });

      it("doesn't hand a kept redirect outside the app to the browser", async () => {
        await Navigation.loadNewPage(
          "/clicked",
          staleTo({to: "https://example.com", type: "redirect"}),
        );

        assert.deepStrictEqual(assignedUrls, []);
        sinon.assert.calledOnce(fetchPageStub);
      });

      // An identity that keeps changing can't keep a navigation going for ever.
      it("gives up after as many tries as a chain of redirects gets", async () => {
        let error = null;

        try {
          await Navigation.loadNewPage(
            "/target",
            staleTo(payloadFor("stale-4")),
            20,
          );
        } catch (caught) {
          error = caught;
        }

        assert.instanceOf(error, HologramRuntimeError);
        sinon.assert.notCalled(fetchPageStub);
      });

      it("is shown when it was described for the identity that lasts", async () => {
        await Navigation.loadNewPage("/target", {
          ...payloadFor("current-1"),
          identityPeriod: IdentityTracker.period,
        });

        assert.deepStrictEqual(assignedUrls, []);
        assert.equal(frames.length, 1);
      });
    });

    describe("entry the page goes into", () => {
      let frames, originalHistoryId, pushStateStub;

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        seedCurrentPage();

        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-left-page";

        pushStateStub = sinon.stub(history, "pushState");
      });

      afterEach(() => {
        pushStateStub.restore();

        BackForward.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        PageRender.virtualDocument = null;
        sessionStorage.clear();
        removeBundleScripts();
      });

      // The prefix tells Hologram's ids from the states scripts push.
      it("gets an id Hologram made", async () => {
        await Navigation.loadNewPage("/clicked", payloadFor("new-entry-1"));
        frames.splice(0).forEach((frame) => frame());

        sinon.assert.calledOnce(pushStateStub);
        assert.match(pushStateStub.firstCall.args[0], /^hologram-/);
      });
    });

    // A page is shown in the next frame, and the visitor can do something else before it comes.
    describe("a later navigation before the page's frame", () => {
      let consoleErrorStub,
        frames,
        originalHistoryId,
        pushStateStub,
        reloadStub,
        replaceStateStub;

      // What the browser does once the frame comes.
      const runFrames = () => frames.splice(0).forEach((frame) => frame());

      beforeEach(() => {
        frames = [];
        window.requestAnimationFrame = (callback) => frames.push(callback);
        seedCurrentPage();

        originalHistoryId = BackForward.historyId;
        BackForward.historyId = "history-left-page";

        consoleErrorStub = sinon.stub(console, "error");
        pushStateStub = sinon.stub(history, "pushState");
        replaceStateStub = sinon.stub(history, "replaceState");

        // The popstate below finds nothing saved for the entry it goes to.
        reloadStub = sinon.stub(BrowserLocation, "reload");
      });

      afterEach(() => {
        reloadStub.restore();
        replaceStateStub.restore();
        pushStateStub.restore();
        consoleErrorStub.restore();

        BackForward.historyId = originalHistoryId;
        delete window.requestAnimationFrame;
        PageRender.virtualDocument = null;
        sessionStorage.clear();
        removeBundleScripts();
      });

      // A click on a link, then Back before the clicked page's frame.
      it("leaves the page off screen when the browser went back or forward before its frame", async () => {
        await Navigation.loadNewPage("/clicked", payloadFor("superseded-1"));
        await BackForward.handlePopstateEvent({state: "history-elsewhere"});
        runFrames();

        sinon.assert.notCalled(pushStateStub);
        assert.isNull(bundleScript("superseded-1"));
      });

      it("lets go of the claim of the page left off screen", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Navigation.loadNewPage("/clicked", {
            ...payloadFor("superseded-7"),
            claimedSubReceipts: claim,
          });

          await BackForward.handlePopstateEvent({state: "history-elsewhere"});
          runFrames();

          assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      // The request for the target takes it over (see Client.fetchPage).
      it("gives the claim of a redirect to the request for its target", async () => {
        fetchPageStub.callsFake(() => null);

        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Navigation.loadNewPage("/clicked", {
            ...redirectTo("/target"),
            claimedSubReceipts: claim,
          });

          const [, , {previousClaim}] = fetchPageStub.firstCall.args;

          assert.strictEqual(previousClaim, claim);
          assert.isTrue(App.subscriptionReceiptRegistry.claims.has(claim));
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      it("lets go of the claim of a redirect out of the app", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();

        try {
          await Navigation.loadNewPage("/clicked", {
            claimedSubReceipts: claim,
            to: "/outside",
            type: "redirect",
          });

          sinon.assert.notCalled(fetchPageStub);
          assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      it("lets go of the claim of a redirect past the hop limit", async () => {
        const claim = App.subscriptionReceiptRegistry.claim();
        let thrownError;

        try {
          await Navigation.loadNewPage(
            "/clicked",
            {...redirectTo("/target"), claimedSubReceipts: claim},
            100,
          );
        } catch (error) {
          thrownError = error;
        }

        try {
          assert.match(thrownError?.message ?? "", /Too many redirects/);
          assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
        } finally {
          App.subscriptionReceiptRegistry.releaseClaims();
        }
      });

      // Back to an entry whose snapshot was refused, so that its page is asked for afresh, then
      // Back again before that page's frame. The entry the browser went to last is not the one the
      // page was meant for, and the page on screen keeps its own entry's id.
      it("leaves the entry the browser went to as it is when the browser went back or forward again before the page's frame", async () => {
        await Navigation.loadNewPage(
          "/entry",
          payloadFor("superseded-2"),
          0,
          "history-entry-refused",
        );

        await BackForward.handlePopstateEvent({state: "history-elsewhere"});
        runFrames();

        sinon.assert.notCalled(replaceStateStub);
        assert.equal(BackForward.historyId, "history-left-page");
      });

      // A Back between #fragments of the page on screen is still what the visitor did last.
      it("leaves the page off screen when the browser moved between #fragments before its frame", async () => {
        await Navigation.loadNewPage("/clicked", payloadFor("superseded-5"));
        await BackForward.handlePopstateEvent({state: "history-left-page"});
        runFrames();

        sinon.assert.notCalled(pushStateStub);
      });

      // A redirect's hop is a round trip, which the browser going back or forward can come in.
      it("leaves the redirect's target off screen when the browser went back or forward during the hop", async () => {
        let showTarget;

        // The outer describe stubs the page fetch already.
        fetchPageStub.callsFake((onSuccess, _onNotPage) => {
          showTarget = onSuccess;
          return null;
        });

        await Navigation.loadNewPage("/clicked", redirectTo("/target"));
        await BackForward.handlePopstateEvent({state: "history-elsewhere"});

        await showTarget(payloadFor("superseded-6"));
        runFrames();

        sinon.assert.notCalled(pushStateStub);
        assert.isNull(bundleScript("superseded-6"));
      });

      it("shows the later page when another page was asked for before the frame", async () => {
        await Navigation.loadNewPage("/first", payloadFor("superseded-3"));
        await Navigation.loadNewPage("/second", payloadFor("superseded-4"));
        runFrames();

        sinon.assert.calledOnce(pushStateStub);
        assert.equal(pushStateStub.firstCall.args[2], "/second");
        assert.isNull(bundleScript("superseded-3"));
      });
    });
  });

  describe("a page that raises while it is put on screen", () => {
    let frames,
      originalComponentsEpoch,
      originalIsServedStateMounted,
      pushStateStub,
      reloadStub,
      replaceLocationStub,
      replaceStateStub,
      showNoticeStub;

    const runFrames = () => frames.splice(0).forEach((frame) => frame());

    // A field that can't be decoded raises once the page's epoch has begun.
    const raisingPayload = (pageDigest) => ({
      ...payloadFor(pageDigest),
      componentRegistry: [4, {t: "m", d: ["i1"]}],
    });

    const raiseBeforeEpoch = () =>
      sinon
        .stub(ActionScheduler, "dropPendingJsInterop")
        .throws(new Error("my early error"));

    beforeEach(() => {
      frames = [];
      originalComponentsEpoch = PageEpochs.componentsEpoch;
      originalIsServedStateMounted = PageMount.isServedStateMounted;
      window.requestAnimationFrame = (callback) => frames.push(callback);
      seedCurrentPage();

      BackForward.historyId = "history-left-page";

      pushStateStub = sinon.stub(history, "pushState");
      reloadStub = sinon.stub(BrowserLocation, "reload");
      replaceLocationStub = sinon.stub(BrowserLocation, "replace");
      replaceStateStub = sinon.stub(history, "replaceState");

      // The real one leaves a timer behind.
      showNoticeStub = sinon.stub(PageFailureNotice, "show");
    });

    afterEach(() => {
      // Restored one by one: the outer describe has stubs of its own.
      ActionScheduler.dropPendingJsInterop.restore?.();
      replaceStateStub.restore();
      replaceLocationStub.restore();
      reloadStub.restore();
      pushStateStub.restore();

      delete window.requestAnimationFrame;
      PageEpochs.componentsEpoch = originalComponentsEpoch;
      PageEpochs.deadEpochs.clear();
      PageMount.isServedStateMounted = originalIsServedStateMounted;
      showNoticeStub.restore();
      PageRender.virtualDocument = null;
      App.subscriptionReceiptRegistry.releaseClaims();
      sessionStorage.clear();
      removeBundleScripts();
    });

    it("goes into a new history entry, with the notice", async () => {
      await Navigation.loadNewPage("/target", raisingPayload("raising-1"));
      assert.throws(runFrames);

      sinon.assert.calledOnceWithExactly(
        pushStateStub,
        BackForward.historyId,
        null,
        "/target",
      );

      assert.notEqual(BackForward.historyId, "history-left-page");
      sinon.assert.calledOnce(showNoticeStub);
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
      sinon.assert.notCalled(reloadStub);
      sinon.assert.notCalled(replaceLocationStub);
    });

    it("goes into the given history entry, with the notice", async () => {
      await Navigation.loadNewPage(
        "/entry",
        raisingPayload("raising-2"),
        0,
        "history-entry-raising",
      );

      assert.throws(runFrames);

      sinon.assert.calledOnceWithExactly(
        replaceStateStub,
        "history-entry-raising",
        null,
        "/entry",
      );

      sinon.assert.notCalled(pushStateStub);
      assert.equal(BackForward.historyId, "history-entry-raising");
      sinon.assert.calledOnce(showNoticeStub);
    });

    it("changes nothing when it raises before the page left is given up", async () => {
      raiseBeforeEpoch();
      const epoch = PageEpochs.domEpoch;

      await Navigation.loadNewPage("/target", payloadFor("raising-3"));
      assert.throws(runFrames, "my early error");
      await waitForEventLoop();

      sinon.assert.notCalled(pushStateStub);
      sinon.assert.notCalled(replaceStateStub);
      sinon.assert.notCalled(reloadStub);
      sinon.assert.notCalled(replaceLocationStub);
      assert.equal(BackForward.historyId, "history-left-page");
      assert.equal(PageEpochs.domEpoch, epoch);
      assert.isFalse(PageEpochs.deadEpochs.has(epoch));
      sinon.assert.notCalled(showNoticeStub);
    });

    // The page left can't stay there: the browser is on another entry.
    it("loads the entry the browser went to when it raises before the page left is given up", async () => {
      raiseBeforeEpoch();

      await Navigation.loadNewPage(
        "/entry",
        payloadFor("raising-4"),
        0,
        "history-entry-raising",
      );

      assert.throws(runFrames, "my early error");
      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(replaceLocationStub, "/entry");
      sinon.assert.notCalled(replaceStateStub);
      assert.equal(BackForward.historyId, "history-left-page");
    });

    it("cancels the waiting mount of an earlier navigation", async () => {
      await Navigation.loadNewPage("/first", payloadFor("raising-5"));
      runFrames();
      assert.isNotNull(MountGate.pendingMount);

      await Navigation.loadNewPage("/second", raisingPayload("raising-6"));
      assert.throws(runFrames);

      assert.isNull(MountGate.pendingMount);
    });

    // Browsers limit how often a page may change the history.
    it("is given up, with the notice, when the browser refuses the history entry", async () => {
      pushStateStub.throws(new Error("my history error"));

      await Navigation.loadNewPage("/target", raisingPayload("raising-10"));
      assert.throws(runFrames, "my history error");

      sinon.assert.calledOnce(showNoticeStub);
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
    });

    // The registry holds the page by then, so what belongs to it isn't dropped.
    it("goes into history and isn't given up when its mount raises, the tab holding its code", async () => {
      const isRegisteredStub = sinon
        .stub(PageCode, "isPageModuleRegistered")
        .returns(true);

      const queueStub = sinon
        .stub(ActionScheduler, "queueServerInits")
        .throws(new Error("my mount error"));

      const originalEntries = AssetPathRegistry.entries;
      AssetPathRegistry.entries = Type.map();

      try {
        await Navigation.loadNewPage("/target", payloadFor("raising-9"));
        assert.throws(runFrames, "my mount error");
      } finally {
        queueStub.restore();
        isRegisteredStub.restore();
        AssetPathRegistry.entries = originalEntries;
        ComponentRegistry.clear();
      }

      sinon.assert.calledOnce(pushStateStub);
      sinon.assert.called(showNoticeStub);
      assert.isTrue(PageEpochs.isSettled());
      assert.isFalse(PageEpochs.deadEpochs.has(PageEpochs.latest()));
    });

    it("lets go of the page's claim", async () => {
      const claim = App.subscriptionReceiptRegistry.claim();

      await Navigation.loadNewPage("/target", {
        ...raisingPayload("raising-7"),
        claimedSubReceipts: claim,
      });

      assert.throws(runFrames);

      assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
    });

    // The registry still holds the page left, which would be saved under the new page's entry.
    it("counts as on its way when it raises before its markup is on screen", async () => {
      await Navigation.loadNewPage("/target", payloadFor("raising-8"));

      sinon.stub(Client, "abortBinding").throws(new Error("my binding error"));

      try {
        assert.throws(runFrames, "my binding error");
      } finally {
        Client.abortBinding.restore();
      }

      assert.isTrue(PageTransition.isPageOnItsWay);
    });
  });

  // Loading the entry while the visitor is leaving the document would cancel the leaving.
  describe("recoverEntry()", () => {
    let clock, reloadStub;

    beforeEach(() => {
      clock = sinon.useFakeTimers({toFake: ["performance", "setTimeout"]});
      reloadStub = sinon.stub(BrowserLocation, "reload");
    });

    afterEach(() => {
      reloadStub.restore();
      clock.restore();
      PageEpochs.deadEpochs.clear();
    });

    it("reloads the entry at once when beforeunload never fired", async () => {
      Navigation.recoverEntry(Navigation.begin());
      await clock.tickAsync(0);

      sinon.assert.calledOnce(reloadStub);
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));
    });

    it("reloads the entry at once when beforeunload fired more than 5 seconds ago", async () => {
      AwaitedReplies.noteBeforeunload();
      clock.tick(5_001);

      Navigation.recoverEntry(Navigation.begin());
      await clock.tickAsync(0);

      sinon.assert.calledOnce(reloadStub);
    });

    it("marks the epoch dead at once and reloads the entry 5 seconds later when beforeunload just fired", async () => {
      AwaitedReplies.noteBeforeunload();
      clock.tick(10);

      Navigation.recoverEntry(Navigation.begin());
      assert.isTrue(PageEpochs.deadEpochs.has(PageEpochs.latest()));

      await clock.tickAsync(4_999);
      sinon.assert.notCalled(reloadStub);

      await clock.tickAsync(1);
      sinon.assert.calledOnce(reloadStub);
    });

    it("loads the given path in the entry after the wait", async () => {
      const replaceLocationStub = sinon.stub(BrowserLocation, "replace");

      try {
        AwaitedReplies.noteBeforeunload();
        clock.tick(10);

        Navigation.recoverEntry(Navigation.begin(), "/entry");
        await clock.tickAsync(5_000);

        sinon.assert.calledOnceWithExactly(replaceLocationStub, "/entry");
        sinon.assert.notCalled(reloadStub);
      } finally {
        replaceLocationStub.restore();
      }
    });

    it("waits another 5 seconds when beforeunload fires again during the wait", async () => {
      AwaitedReplies.noteBeforeunload();
      clock.tick(10);

      Navigation.recoverEntry(Navigation.begin());
      await clock.tickAsync(3_000);
      AwaitedReplies.noteBeforeunload();

      await clock.tickAsync(6_999);
      sinon.assert.notCalled(reloadStub);

      await clock.tickAsync(1);
      sinon.assert.calledOnce(reloadStub);
    });

    it("puts the reload off when beforeunload fires while the store saves", async () => {
      let record;

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
      };

      try {
        Navigation.recoverEntry(Navigation.begin());
        await clock.tickAsync(0);

        AwaitedReplies.noteBeforeunload();
        clock.tick(10);
        record();

        await clock.tickAsync(4_999);
        sinon.assert.notCalled(reloadStub);

        await clock.tickAsync(1);
        sinon.assert.calledOnce(reloadStub);
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // A store write that hangs makes every wait for it last until its deadline.
    it("waits for the store once before it reloads the entry", async () => {
      const saving = sinon.spy(
        () => new Promise((resolve) => setTimeout(resolve, 3_000)),
      );

      Hologram.dataLayer = {saved: saving};

      try {
        Navigation.recoverEntry(Navigation.begin());

        await clock.tickAsync(2_999);
        sinon.assert.notCalled(reloadStub);

        await clock.tickAsync(1);
        sinon.assert.calledOnce(saving);
        sinon.assert.calledOnce(reloadStub);
      } finally {
        Hologram.dataLayer = null;
      }
    });

    it("doesn't reload the entry when a later navigation began during the wait", async () => {
      AwaitedReplies.noteBeforeunload();
      clock.tick(10);

      Navigation.recoverEntry(Navigation.begin());
      await clock.tickAsync(1_000);
      Navigation.begin();
      await clock.tickAsync(20_000);

      sinon.assert.notCalled(reloadStub);
    });
  });

  describe("releaseClaimOf()", () => {
    afterEach(() => App.subscriptionReceiptRegistry.releaseClaims());

    it("releases the claim of the payload", () => {
      const claim = App.subscriptionReceiptRegistry.claim();

      Navigation.releaseClaimOf({claimedSubReceipts: claim});

      assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
    });

    it("does nothing for a payload without a claim, or for no payload", () => {
      const claim = App.subscriptionReceiptRegistry.claim();

      Navigation.releaseClaimOf({type: "page"});
      Navigation.releaseClaimOf(null);
      Navigation.releaseClaimOf(undefined);

      assert.isTrue(App.subscriptionReceiptRegistry.claims.has(claim));
    });
  });
});
