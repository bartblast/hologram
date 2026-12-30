"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  errorsRaisedLater,
  ownUrl,
  registerWebApis,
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
import EtsStorage from "../../assets/js/ets_storage.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import LiveReload from "../../assets/js/live_reload.mjs";
import MountedPage from "../../assets/js/mounted_page.mjs";
import MountGate from "../../assets/js/mount_gate.mjs";
import PageCode from "../../assets/js/page_code.mjs";
import PageCodeRetry from "../../assets/js/page_code_retry.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PageFailureNotice from "../../assets/js/page_failure_notice.mjs";
import PageMount from "../../assets/js/page_mount.mjs";
import PageRender from "../../assets/js/page_render.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import ScriptRegistry from "../../assets/js/script_registry.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import ServerErrorOverlay from "../../assets/js/server_error_overlay.mjs";
import Sse from "../../assets/js/sse.mjs";
import Type from "../../assets/js/type.mjs";
import UiEvents from "../../assets/js/ui_events.mjs";

defineRuntimeGlobals();
registerWebApis();

const cid1 = Type.bitstring("my_component_1");

describe("Hologram", () => {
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

    const pageSnapshot = () => ({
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
    });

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
      sandbox,
      showFailureNoticeStub;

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
      ScriptRegistry.failureHandler = (digest, path, isFetchFailure) =>
        PageCode.handleScriptFailure(digest, path, isFetchFailure);

      originalGlobalFields = Object.fromEntries(
        globalFieldNames.map((name) => [name, globalThis.Hologram[name]]),
      );

      // The start of a document listens on the window and the document, connects and defines the
      // ported functions for good, none of which is to reach the other tests.
      sandbox = sinon.createSandbox();
      showFailureNoticeStub = sandbox.stub(PageFailureNotice, "show");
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
      App.instanceToken = originalInstanceToken;
      AssetPathRegistry.entries = assetPathEntries;
      ComponentRegistry.clear();
      BootState.state = "pending";
      BootState.waiters = [];
      EtsStorage.isRestored = false;
      PageEpochs.deadEpochs.clear();
      PageEpochs.domEpoch = 0;
      BackForward.historyId = originalHistoryId;
      BackForward.isPageAtLocation = false;
      BackForward.isPopstateComing = false;
      BackForward.isSessionSnapshotMoveStarted = false;
      PageMount.hasFailed = false;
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
      PageCodeRetry.reset();
      ScriptRegistry.failureHandler = null;
      ScriptRegistry.paths.clear();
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
        Serializer.serialize(pageSnapshot(), "client"),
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

    // The mount is never going to come.
    it("tells the person and records the page's epoch dead when its setup raises", async () => {
      sandbox
        .stub(ScriptRegistry, "whenLoaded")
        .throws(new Error("my setup error"));

      await runDocumentRaising();

      sinon.assert.calledOnce(showFailureNoticeStub);
      assert.isTrue(PageEpochs.isLeft(PageEpochs.latest()));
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

    it("mounts the page when one of the document's own scripts loads after it failed", async () => {
      globalThis.Hologram.pendingScripts = [];

      // What the start does when the document starts, which happens once per file.
      MountGate.require(["document-error-page"]);

      ScriptRegistry.markRequested([
        {
          digest: "document-error-page",
          path: "/hologram/page-ErrorPage-document-error-page.js",
        },
      ]);

      await runDocument();

      assert.lengthOf(
        errorsRaisedLater(() =>
          ScriptRegistry.markFailed("document-error-page"),
        ),
        1,
      );

      await waitForEventLoop();

      assert.isFalse(PageMount.isServedStateMounted);

      globalThis.Hologram.pendingScripts = [
        {define: () => null, digest: "document-error-page"},
      ];

      PageCode.defineLoadedScripts();

      assert.isTrue(PageMount.isServedStateMounted);
    });

    // Before the first mount no page can answer for an action.
    describe("with actions the page's scripts dispatch before the first mount", () => {
      let executeActionStub;

      const executedActions = () =>
        executeActionStub
          .getCalls()
          .map(({args: [action]}) =>
            Interpreter.inspect(
              Erlang_Maps["get/2"](Type.atom("name"), action),
            ),
          );

      const assertDropped = (warnStub, actionNames) => {
        sinon.assert.callCount(warnStub, actionNames.length);

        actionNames.forEach((actionName, index) =>
          assert.include(warnStub.getCall(index).args.join(" "), actionName),
        );

        sinon.assert.notCalled(executeActionStub);
        assert.deepStrictEqual(ActionScheduler.pendingJsInteropActions, []);
        assert.deepStrictEqual(ActionQueue.entries, []);
      };

      beforeEach(() => {
        executeActionStub = sandbox.stub(ActionRunner, "execute");

        // The tests before have mounted a page in this document.
        MountedPage.set({
          pageModule: null,
          pageParams: null,
          requestedPage: null,
        });

        // The runtime takes the shim's buffer over when the document starts, which happens once per
        // file.
        const buffer = [["shim_action", "page", {}]];
        globalThis.Hologram._pendingJsInteropActions = buffer;
        ActionScheduler.pendingJsInteropActions = buffer;
      });

      afterEach(() => {
        ActionQueue.entries = [];
        ActionScheduler.pendingJsInteropActions = [];
      });

      it("runs them once the page mounts, after the ones the shim buffered", async () => {
        globalThis.Hologram.pendingScripts = [];

        // What the start does when the document starts, which happens once per file.
        MountGate.require(["document-error-page"]);

        await runDocument();

        ActionScheduler.dispatch("runtime_action_1", "page");
        ActionScheduler.dispatch("runtime_action_2", "page");
        await waitForEventLoop();

        sinon.assert.notCalled(executeActionStub);

        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "document-error-page"},
        ];

        PageCode.defineLoadedScripts();

        assert.deepStrictEqual(executedActions(), [
          ":shim_action",
          ":runtime_action_1",
          ":runtime_action_2",
        ]);
      });

      it("drops them with a warning when the page's script can't run", async () => {
        const warnStub = sandbox.stub(console, "warn");
        globalThis.Hologram.pendingScripts = [];
        MountGate.require(["document-error-page"]);

        await runDocument();

        ActionScheduler.dispatch("runtime_action", "page");

        PageCode.handleScriptFailure(
          "document-error-page",
          "/hologram/page-ErrorPage-document-error-page.js",
          false,
        );

        assertDropped(warnStub, ["shim_action", "runtime_action"]);
      });

      it("drops them with a warning when the start raises before it took over the shim, and those dispatched later", async () => {
        const warnStub = sandbox.stub(console, "warn");
        ActionScheduler.pendingJsInteropActions = [];

        sandbox
          .stub(ScriptRegistry, "whenLoaded")
          .throws(new Error("my setup error"));

        await runDocumentRaising();

        assertDropped(warnStub, ["shim_action"]);

        globalThis.Hologram.dispatchAction("later_action", "page");
        await waitForEventLoop();

        assertDropped(warnStub, ["shim_action", "later_action"]);
      });

      it("drops them with a warning when the start raises after it took over the shim", async () => {
        const warnStub = sandbox.stub(console, "warn");
        delete globalThis.Hologram._pendingJsInteropActions;

        sandbox
          .stub(ScriptRegistry, "whenLoaded")
          .throws(new Error("my setup error"));

        await runDocumentRaising();

        assertDropped(warnStub, ["shim_action"]);
      });

      it("drops them with a warning on a Back or Forward after the start failed", async () => {
        const warnStub = sandbox.stub(console, "warn");
        const reloadStub = sandbox.stub(BrowserLocation, "reload");
        globalThis.Hologram.pendingScripts = [];
        MountGate.require(["document-error-page"]);

        await runDocument();

        errorsRaisedLater(() =>
          ScriptRegistry.markFailed("document-error-page"),
        );

        await waitForEventLoop();

        sinon.assert.notCalled(warnStub);

        await BackForward.handlePopstateEvent({state: "history-other"});

        sinon.assert.calledOnce(reloadStub);
        assertDropped(warnStub, ["shim_action"]);
      });

      // It can't be converted, which raises.
      describe("one of them without a target", () => {
        let errorsRaisedOnTheirOwn, warnStub;

        const assertTargetlessRaised = () => {
          assert.lengthOf(errorsRaisedOnTheirOwn, 1);
          assert.instanceOf(errorsRaisedOnTheirOwn[0], TypeError);
        };

        beforeEach(() => {
          errorsRaisedOnTheirOwn = [];
          warnStub = sandbox.stub(console, "warn");

          // An error raised in a microtask would end the test run.
          sandbox.stub(globalThis, "queueMicrotask").callsFake((callback) =>
            Promise.resolve()
              .then(callback)
              .catch((error) => errorsRaisedOnTheirOwn.push(error)),
          );

          const buffer = [
            ["good_action_1", "page", {}],
            ["targetless_action", undefined, {}],
            ["good_action_2", "page", {}],
          ];

          globalThis.Hologram._pendingJsInteropActions = buffer;
          ActionScheduler.pendingJsInteropActions = buffer;
        });

        it("mounts the page and runs the others", async () => {
          await runDocument();
          await waitForEventLoop();

          assert.isTrue(PageMount.isServedStateMounted);

          assert.deepStrictEqual(executedActions(), [
            ":good_action_1",
            ":good_action_2",
          ]);

          assertTargetlessRaised();
        });

        it("raises the start's own error when the start raises, and drops the others", async () => {
          const error = new Error("my setup error");
          sandbox.stub(ScriptRegistry, "whenLoaded").throws(error);

          const unhandledRejections = await runDocumentRaising();

          assert.include(unhandledRejections, error);
          assertDropped(warnStub, ["good_action_1", "good_action_2"]);
          assertTargetlessRaised();
        });

        it("loads the entry afresh on a Back or Forward after the start failed", async () => {
          const reloadStub = sandbox.stub(BrowserLocation, "reload");
          globalThis.Hologram.pendingScripts = [];
          MountGate.require(["document-error-page"]);

          await runDocument();
          BootState.fail();

          await BackForward.handlePopstateEvent({state: "history-other"});
          await waitForEventLoop();

          sinon.assert.calledOnce(reloadStub);
          assertDropped(warnStub, ["good_action_1", "good_action_2"]);
          assertTargetlessRaised();
        });

        it("tells the person when the page's script can't run", async () => {
          globalThis.Hologram.pendingScripts = [];
          MountGate.require(["document-error-page"]);

          await runDocument();

          PageCode.handleScriptFailure(
            "document-error-page",
            "/hologram/page-ErrorPage-document-error-page.js",
            false,
          );

          await waitForEventLoop();

          sinon.assert.calledOnce(showFailureNoticeStub);
          assertDropped(warnStub, ["good_action_1", "good_action_2"]);
          assertTargetlessRaised();
        });
      });

      // The restore moves the epoch on from the one the actions were dispatched under.
      it("runs them on the page the start restores from its snapshot", async () => {
        sandbox
          .stub(BackForward, "restoreStartSnapshot")
          .callsFake(async () => {
            ActionScheduler.dispatch("runtime_action", "page");
            await waitForEventLoop();

            BackForward.restoreDocumentSnapshot(pageSnapshot());
          });

        await runDocument();
        await waitForEventLoop();

        assert.deepStrictEqual(executedActions(), [
          ":shim_action",
          ":runtime_action",
        ]);
      });

      // The epoch of what is displayed follows the restore's only in the frame of the first render.
      it("runs one dispatched between the restore from a snapshot and the first render", async () => {
        const originalVirtualDocument = PageRender.virtualDocument;
        const frames = [];

        PageRender.virtualDocument = null;
        window.requestAnimationFrame = (callback) => frames.push(callback);

        sandbox
          .stub(BackForward, "restoreStartSnapshot")
          .callsFake(async () =>
            BackForward.restoreDocumentSnapshot(pageSnapshot()),
          );

        try {
          await runDocument();

          ActionScheduler.dispatch("runtime_action", "page");
          await waitForEventLoop();

          sinon.assert.notCalled(executeActionStub);
          assert.lengthOf(frames, 1);

          frames[0]();
          await waitForEventLoop();

          assert.deepStrictEqual(executedActions(), [
            ":shim_action",
            ":runtime_action",
          ]);
        } finally {
          PageRender.virtualDocument = originalVirtualDocument;
        }
      });
    });

    // The document is still there until the reload a Back or Forward asks for goes through.
    describe("on Back or Forward when one of the document's own scripts failed", () => {
      let reloadStub;

      beforeEach(() => {
        reloadStub = sandbox.stub(BrowserLocation, "reload");
        globalThis.Hologram.pendingScripts = [];

        // What the start does when the document starts, which happens once per file.
        MountGate.require(["document-error-page"]);

        ScriptRegistry.markRequested([
          {
            digest: "document-error-page",
            path: "/hologram/page-ErrorPage-document-error-page.js",
          },
        ]);
      });

      const failScript = () =>
        errorsRaisedLater(() =>
          ScriptRegistry.markFailed("document-error-page"),
        );

      const loadScript = () => {
        globalThis.Hologram.pendingScripts = [
          {define: () => null, digest: "document-error-page"},
        ];

        PageCode.defineLoadedScripts();
      };

      it("doesn't mount the page when the script loads after the start failed", async () => {
        await runDocument();

        failScript();
        await waitForEventLoop();

        assert.equal(BootState.state, "failed");
        assert.isNotNull(MountGate.pendingMount);

        await BackForward.handlePopstateEvent({state: "history-other"});

        sinon.assert.calledOnce(reloadStub);

        loadScript();

        assert.isFalse(PageMount.isServedStateMounted);
      });

      // The start counts as failed until the first render, which comes a frame after the mount.
      it("leaves the page its actions when a later fetch got the script and only the first render is to come", async () => {
        window.requestAnimationFrame = () => null;

        await runDocument();

        failScript();
        await waitForEventLoop();

        loadScript();

        assert.isTrue(PageMount.isMounting);
        assert.equal(BootState.state, "failed");

        await BackForward.handlePopstateEvent({state: "history-other"});

        sinon.assert.calledOnce(reloadStub);
        assert.isFalse(PageEpochs.isLeft(PageEpochs.latest()));
      });

      it("doesn't mount the page when the popstate waited for the start", async () => {
        let endSetUp;

        sandbox.stub(BackForward, "restoreStartSnapshot").returns(
          new Promise((resolve) => {
            endSetUp = resolve;
          }),
        );

        const popstate = BackForward.handlePopstateEvent({
          state: "history-other",
        });

        await runDocument();
        sinon.assert.notCalled(reloadStub);

        failScript();
        await popstate;

        sinon.assert.calledOnce(reloadStub);

        endSetUp();
        await waitForEventLoop();

        assert.isNull(MountGate.pendingMount);

        loadScript();

        assert.isFalse(PageMount.isServedStateMounted);
      });
    });
  });
});
