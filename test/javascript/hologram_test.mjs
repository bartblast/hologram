"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  errorsRaisedLater,
  ownUrl,
  registerWebApis,
  setDevTools,
  sinon,
  snapshotKeyOf,
  waitForEventLoop,
} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ActionScheduler from "../../assets/js/action_scheduler.mjs";
import App from "../../assets/js/app.mjs";
import AssetPathRegistry from "../../assets/js/asset_path_registry.mjs";
import AwaitedReplies from "../../assets/js/awaited_replies.mjs";
import BackForward from "../../assets/js/back_forward.mjs";
import BootData from "../../assets/js/boot_data.mjs";
import BootState from "../../assets/js/boot_state.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import ClickHold from "../../assets/js/click_hold.mjs";
import Client from "../../assets/js/client.mjs";
import ComponentRegistry from "../../assets/js/component_registry.mjs";
import ERTS from "../../assets/js/erts.mjs";
import ErrorCode from "../../assets/js/error_code.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LeftPageStores from "../../assets/js/left_page_stores.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import LogLevel from "../../assets/js/erts/log_level.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import PortedFunctions from "../../assets/js/ported_functions.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";
import Sse from "../../assets/js/sse.mjs";
import Type from "../../assets/js/type.mjs";
import UiEvents from "../../assets/js/ui_events.mjs";
import UncaughtErrors from "../../assets/js/uncaught_errors.mjs";

defineRuntimeGlobals();
registerWebApis();

const cid1 = Type.bitstring("my_component_1");

describe("Hologram", () => {
  describe("handleBeforeunloadEvent()", () => {
    let executeActionStub, savePageSnapshotStub;

    const actionSpecDom = Type.keywordList([
      [Type.atom("text"), Type.bitstring("my_action")],
    ]);

    beforeEach(() => {
      ActionQueue.entries = [];

      executeActionStub = sinon.stub(ActionRunner, "execute");
      savePageSnapshotStub = sinon.stub(BackForward, "savePageSnapshot");

      const event = new window.MouseEvent("click");
      ClickHold.hold(event, {}, 0);
      UiEvents.handle(event, "click_outside", actionSpecDom, cid1)();
    });

    afterEach(() => {
      ClickHold.release();
      ActionQueue.entries = [];
      sinon.restore();
    });

    it("runs the actions held for a click before it saves the page", () => {
      sinon.assert.notCalled(executeActionStub);

      Hologram.handleBeforeunloadEvent();

      sinon.assert.calledOnce(executeActionStub);
      sinon.assert.calledOnceWithExactly(savePageSnapshotStub, true);

      sinon.assert.callOrder(executeActionStub, savePageSnapshotStub);
    });

    it("saves the page when a held action raises", () => {
      executeActionStub.throws(new Error("action failed"));

      assert.throws(
        () => Hologram.handleBeforeunloadEvent(),
        Error,
        "action failed",
      );

      sinon.assert.calledOnceWithExactly(savePageSnapshotStub, true);
    });
  });

  describe("handlePageshowEvent()", () => {
    let calls, clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({toFake: ["performance"]});

      calls = {
        check: sinon.stub(PageUser, "checkIdentity").resolves(),
        connect: sinon.stub(Client, "connect"),
        isConnected: sinon.stub(Client, "isConnected").returns(true),
        reload: sinon.stub(BrowserLocation, "reload"),
        resumeBroadcast: sinon.stub(IdentityBroadcast, "resume"),
        resumeStream: sinon.stub(Sse, "resume"),
      };
    });

    afterEach(() => {
      Object.values(calls).forEach((stub) => stub.restore());
      clock.restore();
    });

    const failFromLeaving = (epoch) => {
      const entry = AwaitedReplies.add(epoch, "my_command");

      AwaitedReplies.noteBeforeunload();
      AwaitedReplies.markFailed(entry);
    };

    // A leave prompt of the app's can stop the reload, and the page then stays.
    it("resumes the page before it loads it afresh when leaving it failed a command", () => {
      failFromLeaving(PageEpochs.componentsEpoch);

      Hologram.handlePageshowEvent({persisted: true});

      sinon.assert.calledOnce(calls.reload);

      for (const name of [
        "resumeBroadcast",
        "check",
        "resumeStream",
        "connect",
      ]) {
        sinon.assert.calledOnce(calls[name]);
        sinon.assert.callOrder(calls[name], calls.reload);
      }
    });

    it("loads the page afresh when a command failed long after the beforeunload of the leaving", () => {
      const entry = AwaitedReplies.add(
        PageEpochs.componentsEpoch,
        "my_command",
      );

      AwaitedReplies.noteBeforeunload();
      clock.tick(5_001);
      AwaitedReplies.markFailed(entry);

      Hologram.handlePageshowEvent({persisted: true});

      sinon.assert.calledOnce(calls.reload);
    });

    it("loads the page afresh when a command failed and beforeunload never fired", () => {
      AwaitedReplies.markFailed(
        AwaitedReplies.add(PageEpochs.componentsEpoch, "my_command"),
      );

      clock.tick(60_000);

      Hologram.handlePageshowEvent({persisted: true});

      sinon.assert.calledOnce(calls.reload);
    });

    for (const [state, prepare] of [
      ["with no command", () => null],
      [
        "with a command in flight",
        () => AwaitedReplies.add(PageEpochs.componentsEpoch, "my_command"),
      ],
      [
        "with a command that failed before the leaving",
        () => {
          AwaitedReplies.markFailed(
            AwaitedReplies.add(PageEpochs.componentsEpoch, "my_command"),
          );

          clock.tick(1);
          AwaitedReplies.noteBeforeunload();
        },
      ],
      [
        "when the leaving failed only a command of another page",
        () => failFromLeaving(PageEpochs.componentsEpoch + 1),
      ],
    ]) {
      it(`resumes a page from the cache ${state}`, () => {
        prepare();

        Hologram.handlePageshowEvent({persisted: true});

        sinon.assert.notCalled(calls.reload);
        sinon.assert.calledOnce(calls.check);
        sinon.assert.calledOnce(calls.resumeStream);
      });
    }

    // The browser can go back past the page on screen, to another page of the same document, whose
    // own snapshot its popstate restores.
    it("doesn't load another page's entry afresh when leaving failed a command", () => {
      const originalHistoryId = BackForward.historyId;
      const originalState = history.state;

      BackForward.historyId = "hologram-page-on-screen";
      history.replaceState("hologram-other-page", null);

      try {
        failFromLeaving(PageEpochs.componentsEpoch);

        Hologram.handlePageshowEvent({persisted: true});

        sinon.assert.notCalled(calls.reload);
        sinon.assert.calledOnce(calls.resumeStream);
      } finally {
        BackForward.historyId = originalHistoryId;
        history.replaceState(originalState, null);
      }
    });

    it("doesn't load a page that was not in the cache afresh when leaving failed a command", () => {
      failFromLeaving(PageEpochs.componentsEpoch);

      Hologram.handlePageshowEvent({persisted: false});

      sinon.assert.notCalled(calls.reload);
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
      instanceToken: "my_instance_id-token",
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
      "instanceToken",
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
      originalInstanceToken,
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
      originalInstanceToken = App.instanceToken;
      originalPagePath = BackForward.pagePath;

      BackForward.isSessionSnapshotMoveStarted = true;

      // The runtime sets it when the document starts, which happens once per file.
      ScriptRegistry.failureHandler = (digest) =>
        PageCode.handleScriptFailure(digest);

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

      setDevTools();
      globalThis.Hologram.config.errorOverlay = true;
      globalThis.Hologram._pendingJsInteropActions = [];

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "document-error-page"},
      ];

      block = document.createElement("script");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      block.type = "application/json";
      block.id = "hologram-boot-data";
      block.textContent = JSON.stringify(bootData);
      document.body.appendChild(block);
    });

    afterEach(() => {
      ServerErrorOverlay.hide();
      Hologram.devTools = null;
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
      App.instanceToken = originalInstanceToken;
      AssetPathRegistry.entries = assetPathEntries;
      ComponentRegistry.clear();
      BootState.state = "pending";
      BootState.waiters = [];
      PageEpochs.deadEpochs.clear();
      PageEpochs.domEpoch = 0;
      BackForward.historyId = originalHistoryId;
      BackForward.isPageAtLocation = false;
      BackForward.isPopstateComing = false;
      BackForward.isSessionSnapshotMoveStarted = false;
      PageMount.isMounting = false;
      PageMount.isServedStateMounted = false;
      PageUser.identityPeriod = null;
      BackForward.pagePath = originalPagePath;
      BackForward.pageUrl = null;
      PageEpochs.registryEpoch = 0;
      LiveReload.pageBundleDigests.clear();
      LiveReload.requestedPageDigests.clear();
      MountGate.require([]);
      MountGate.cancel();
      ERTS.pageOrigin = null;
      ERTS.workerPool = null;
      ScriptRegistry.failureHandler = null;
      ScriptRegistry.loadHandler = null;
      ScriptRegistry.paths.clear();
      ScriptRegistry.reportedLoads.clear();
      ScriptRegistry.unsettledRequests.clear();
      ScriptRegistry.statuses.clear();
      ScriptRegistry.waiters = [];
    });

    // A document starts once per copy of the module, so each of these tests starts one of its own.
    const startFreshDocument = async (copyName, dataLayer = null) => {
      const {default: FreshHologram} = await import(
        `../../assets/js/hologram.mjs?${copyName}`
      );

      IdentityTracker.init(bootData.identityTag, bootData.userSeal);
      FreshHologram.dataLayer = dataLayer;
      FreshHologram.run();
      await waitForEventLoop();
    };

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
            instanceToken: "restored-instance-token",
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

      PageMount.isServedStateMounted = true;

      await runDocument();

      assert.equal(App.instanceId, "restored-instance");
      assert.equal(App.instanceToken, "restored-instance-token");
      assert.isFalse(PageMount.isServedStateMounted);
      assert.equal(
        overlay().lastChild.textContent,
        "** (RuntimeError) my message",
      );

      // Checked here, since the document listens only when it starts, which this test does.
      const preload = sandbox.stub(ErrorCode, "preload");

      const goOnline = () =>
        window.addEventListener.args
          .filter(([type]) => type === "online")
          .forEach(([_type, listener]) => listener());

      for (const state of ["pending", "failed"]) {
        BootState.state = state;
        goOnline();
      }

      sinon.assert.notCalled(preload);

      BootState.state = "rendered";
      goOnline();

      sinon.assert.calledOnce(preload);

      // The event is passed on too, as a JS error that left a callback has its entry replaced
      const handle = sandbox.stub(UncaughtErrors, "handle");
      const error = new Error("my message");
      const errorEvent = {error, target: window};
      const rejectionEvent = {reason: error};

      for (const [type, event] of [
        ["error", errorEvent],
        ["unhandledrejection", rejectionEvent],
      ]) {
        window.addEventListener.args
          .filter(([listenedType]) => listenedType === type)
          .forEach(([_type, listener]) => listener(event));
      }

      assert.deepStrictEqual(handle.args, [
        [error, errorEvent],
        [error, rejectionEvent],
      ]);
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

      assert.isTrue(PageMount.isServedStateMounted);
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

    it("sets the log level once the state is shared with the workers", async () => {
      const install = sandbox.stub(LogLevel, "install");
      // From the same sandbox, since each one counts its calls on its own.
      const shareState = sandbox.spy();
      ERTS.workerPool = {addScript: sandbox.spy(), shareState: shareState};

      await runDocument();

      sinon.assert.calledOnce(install);
      sinon.assert.callOrder(shareState, install);
    });

    it("defines the ported functions, then prepares the data layer, then defines the scripts", async () => {
      const events = [];

      sandbox
        .stub(PortedFunctions, "define")
        .callsFake(() => events.push("define ported functions"));

      sandbox.stub(IdentityBroadcast, "start");

      globalThis.Hologram.pendingScripts = [
        {
          define: () => events.push("define script"),
          digest: "document-error-page",
        },
      ];

      await startFreshDocument("with-data-layer", {
        boot: () => Promise.resolve(),
        prepareRuntime: () => events.push("prepare data layer"),
      });

      assert.deepStrictEqual(events, [
        "define ported functions",
        "prepare data layer",
        "define script",
      ]);
    });

    it("tells the pool of workers about the document's own scripts and the later ones", async () => {
      const addScript = sinon.spy();
      const shareState = sinon.spy();
      ERTS.workerPool = {addScript: addScript, shareState: shareState};

      await startFreshDocument("with-worker-pool");

      const documentScript = {
        digest: "document-error-page",
        path: PageCode.pageBundlePath(errorPageModule, "document-error-page"),
      };

      sinon.assert.calledOnce(shareState);
      assert.isTrue(shareState.calledBefore(addScript));
      sinon.assert.calledOnceWithExactly(addScript, documentScript, false);

      const laterScript = {digest: "later", path: "/hologram/chunk-later.js"};
      ScriptRegistry.markRequested([laterScript]);

      // One that was outdated while it was on its way, and that something needs all the same.
      ScriptRegistry.outdatedDigests.set("later", 1);
      ScriptRegistry.neededDigests.add("later");

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "later"},
      ];

      try {
        PageCode.defineLoadedScripts();
      } finally {
        ScriptRegistry.outdatedDigests.delete("later");
        ScriptRegistry.neededDigests.delete("later");
      }

      assert.deepStrictEqual(addScript.args, [
        [documentScript, false],
        [laterScript, true],
      ]);
    });

    it("gives the processes started outside others the page whose components the registry holds, and its user", async () => {
      const originalComponentsEpoch = PageEpochs.componentsEpoch;
      await startFreshDocument("with-page-origin");

      try {
        // As while a history restore waits for its page's code.
        PageEpochs.componentsEpoch = 3;
        PageEpochs.registryEpoch = 4;
        sandbox.stub(PageUser, "actorKeyChanges").returns(2);

        assert.deepStrictEqual(ERTS.pageOrigin(), {
          epoch: 3,
          actorKeyChanges: 2,
        });
      } finally {
        PageEpochs.componentsEpoch = originalComponentsEpoch;
      }
    });

    // The page on screen gets its room in session storage first.
    it("makes the held stores of the pages left when the document is left, after it saves the page on screen", async () => {
      const listenForPagehide = sandbox.spy(BackForward, "listenForPagehide");
      const listen = sandbox.spy(LeftPageStores, "listen");

      await startFreshDocument("with-left-page-stores");

      sinon.assert.calledOnce(listenForPagehide);
      sinon.assert.calledOnce(listen);
      sinon.assert.callOrder(listenForPagehide, listen);
    });

    it("sets no load handler without a pool of workers", async () => {
      await startFreshDocument("without-worker-pool");

      assert.isTrue(ScriptRegistry.isLoaded(["document-error-page"]));
      assert.isNull(ScriptRegistry.loadHandler);
    });
  });
});
