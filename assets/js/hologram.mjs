"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import App from "./app.mjs";
import AwaitedReplies from "./awaited_replies.mjs";
import BackForward from "./back_forward.mjs";
import BootData from "./boot_data.mjs";
import BootState from "./boot_state.mjs";
import BrowserLocation from "./browser_location.mjs";
import ClickHold from "./click_hold.mjs";
import Client from "./client.mjs";
import Debouncer from "./debouncer.mjs";
import ERTS from "./erts.mjs";
import ErrorCode from "./error_code.mjs";
import IdentityBroadcast from "./identity_broadcast.mjs";
import InitialScripts from "./initial_scripts.mjs";
import Interpreter from "./interpreter.mjs";
import LeftPageStores from "./left_page_stores.mjs";
import LogLevel from "./erts/log_level.mjs";
import MountData from "./mount_data.mjs";
import MountGate from "./mount_gate.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageMount from "./page_mount.mjs";
import PageUser from "./page_user.mjs";
import PortedFunctions from "./ported_functions.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Sse from "./sse.mjs";
import Type from "./type.mjs";
import UncaughtErrors from "./uncaught_errors.mjs";

// Starts the runtime in the document the server sent, up to the mount of its page, and handles the
// document being left and shown again.
export default class Hologram {
  // The data layer's class (see data_layer.mjs), set by the runtime entry file of an app with a data
  // model and null for an app without one. Public because the entry file sets it.
  static dataLayer = null;

  // The dev tools' class (see dev_tools.mjs), set by the runtime entry file of a build that ships
  // them and null for one that doesn't. Public because the entry file sets it.
  static devTools = null;

  // The snapshot of the history entry this document was loaded for, found while the runtime was
  // starting and handed by #setUp to the restore, which can still pass it over (see
  // BackForward.restoreStartSnapshot). Null when there is none, and once it is handed over.
  static #documentSnapshot = null;

  static #isInitiated = false;

  // Made public to make tests easier
  //
  // Saves the page to session storage, which is written synchronously: a write to OPFS is async
  // and may not finish before the document goes away. The next document moves the copy to OPFS
  // (see PageSnapshots.moveSessionCopies).
  //
  // A click or a submit can leave the document before the timer that ends the hold on its
  // dispatches, like one that submits a form to the server. So the hold ends here, for the page to
  // be saved with the $click_outside action's render in place. An action that raises doesn't stop
  // the save.
  static handleBeforeunloadEvent() {
    try {
      ClickHold.release();
    } finally {
      BackForward.savePageSnapshot(true);
      AwaitedReplies.noteBeforeunload();
    }
  }

  // Made public to make tests easier
  static handlePageshowEvent(event) {
    // A page the browser brings back from its back/forward cache.
    if (event.persisted) {
      // Also for the pages left inside the app before, which a Back can go to later (see
      // BackForward.#refusalOf).
      AwaitedReplies.markFailuresOfLeaving();

      // Before the check and the stream's handshake go out: a login whose tag was posted with its
      // cookie in before the channel opened has that cookie in their requests, and a post that comes
      // later is heard.
      IdentityBroadcast.resume();

      PageUser.checkIdentity();
      Sse.resume();
    }

    // Reconnect when page is restored from bfcache OR when navigating back from external page
    if (event.persisted || !Client.isConnected()) {
      Client.connect(true);
    }

    // Some browsers, like Safari, keep a page left before a command's reply and fail the request, so
    // the page would wait for the reply for good. It's loaded afresh instead. A reload isn't a Back or
    // Forward load, so the next document doesn't look for the page's snapshot (see
    // BackForward.findDocumentSnapshot). Last, since a leave prompt of the app's can stop the reload,
    // and the page then goes on with everything above resumed.
    //
    // Not when the browser came back on another page's entry: the reload would load that page afresh,
    // while its popstate can restore it from its snapshot.
    if (
      event.persisted &&
      !BackForward.isOnOtherPageEntry() &&
      AwaitedReplies.hasFailureFromLeaving(
        AwaitedReplies.list(PageEpochs.componentsEpoch),
      )
    ) {
      BrowserLocation.reload();
    }
  }

  static run() {
    // First, so that the workers get every atom that the page makes.
    ERTS.workerPool?.shareState();

    // Before any code of the app can log, and after the above, so that the workers get the level too.
    LogLevel.install();

    $.#onReady(async () => {
      try {
        await $.#setUp();
      } catch (error) {
        BootState.fail();
        throw error;
      }

      PageMount.mountDocument();
    });
  }

  // Gives the code outside the page's runtime what it reaches the runtime through.
  static #exposeGlobals() {
    console.inspect = (term) => console.log(Interpreter.inspect(term));

    // The page whose components the registry holds, since they are what is rendered and what gets
    // initialized outside the processes.
    ERTS.pageOrigin = () => PageUser.originOf(PageEpochs.componentsEpoch);

    ActionScheduler.takeOverShim();
    globalThis.Hologram.dispatchAction = ActionScheduler.dispatch;
  }

  // Executed only once, on the initial page load.
  static async #init() {
    // First, since everything below can read the data model: the handlers registered here as much
    // as the boot itself.
    await PageCode.defineDataModel();

    // Next, since the boot data block is found by the nonce, and the page snapshot read below can
    // hold stored functions, which compile through a script element that needs it.
    App.loadCspNonce();

    // Then, since the identity, the data layer's boot and the document's own scripts below are read
    // from it.
    BootData.read();

    $.#listenForErrors();

    window.addEventListener("beforeunload", $.handleBeforeunloadEvent);

    const documentEntry = $.#takeOverHistory();

    $.#listenForPageEvents();

    PageUser.initIdentity();

    // Recorded before the snapshot's lookup is awaited: a jump to a #fragment can come at any point
    // from here on. Tagging the entry below doesn't change the URL, and a snapshot restored at boot
    // is of the page the document was loaded for, under that URL.
    BackForward.pagePath = documentEntry.pathname;

    BackForward.initHistoryId(documentEntry);

    $.#documentSnapshot = await BackForward.findDocumentSnapshot(documentEntry);

    // The data layer's replica identity, durable store and tab group, before the mount: the restore
    // that follows the mount runs synchronously, and the group is joined before the stream opens.
    // The actor is read only when the group is named by it - the mount finds it already read, as it
    // has always taken what is held over what the page defines.
    await $.dataLayer?.boot({
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      readActorKey: () => MountData.holdBootData(BootData.data).actorKey,
      replica: {
        id: globalThis.Hologram.replicaId,
        token: globalThis.Hologram.replicaToken,
      },
    });

    // Only with a data layer, whose catch-up is what a tag another tab posts leads to: without
    // one there is nothing to catch up. And only after its boot, which copies the tracker's tag
    // into the tag the stream follows: a tag taken in before that would have the first handshake
    // name it as followed over the previous user's rows, while one taken in after makes the
    // handshake name another tag than the followed one, which the stream then follows.
    if ($.dataLayer) {
      IdentityBroadcast.start();
    }

    App.maybeLoadInstanceId();
    Client.connect(false);

    // A web worker defines them itself.
    Type.ignoringNewAtoms(() => {
      PortedFunctions.define();
      $.dataLayer?.defineManuallyPortedFunctions();
    });

    // PageRender.virtualDocument stays null here: the first PageRender.render() mirrors itself onto
    // the server's DOM, which is what makes those nodes survive the first patch. Reading the page
    // into a vdom of its own instead would describe it in terms the render never uses - the keys it
    // carries are the render's, not the markup's - and every node would fail to match and be
    // rebuilt.

    $.#exposeGlobals();
    $.#loadInitialScripts();

    $.#isInitiated = true;
  }

  static #listenForErrors() {
    window.addEventListener("error", (event) => {
      UncaughtErrors.handle(event.error, event);
    });

    // Async action errors surface as rejected Promises (from the .then() path
    // in ActionRunner.execute) and fire "unhandledrejection" instead of "error".
    window.addEventListener("unhandledrejection", (event) => {
      UncaughtErrors.handle(event.reason, event);
    });

    // The code that builds error messages is fetched after a mount (see PageMount), which fails while
    // the browser is offline. Before the first render there is nothing to retry, and the fetch would
    // compete with the scripts that render needs.
    window.addEventListener("online", () => {
      if (BootState.state === "rendered") {
        ErrorCode.preload();
      }
    });
  }

  static #listenForPageEvents() {
    // The page is being left, for good or into the browser's back/forward cache.
    window.addEventListener("pagehide", () => {
      Sse.suspend();
      IdentityBroadcast.suspend();
    });

    // After BackForward's listener, so that the page on screen gets its room in session storage first.
    LeftPageStores.listen();

    window.addEventListener("pageshow", $.handlePageshowEvent);

    // Losing focus definitively ends any burst of events from an element, so its pending
    // debounced dispatches fire now instead of waiting out the rest of their windows.
    document.addEventListener("focusout", (event) =>
      Debouncer.flush(event.target),
    );

    // Capture phase guarantees the flush precedes the form's own bound handler reading the event
    // payload and dispatching.
    document.addEventListener("submit", ClickHold.flushForm, true);
  }

  static #loadInitialScripts() {
    // A page bundle or a chunk announces itself when it has run (see ScriptRegistry), which can be
    // before or after this point: the ones that ran already are defined here, the rest as they
    // announce themselves.
    document.addEventListener("hologram:scriptLoaded", () =>
      PageCode.defineLoadedScripts(),
    );

    // The document's own page bundle and chunks are what its mount waits for. Their script
    // elements are in the document the server sent, so they are not requested. The mount's wait
    // and the handlers are set before the scripts are tracked, which can find some of them failed
    // already, and before the first ones are defined.
    MountGate.require(InitialScripts.digests());
    ScriptRegistry.failureHandler = (digest) =>
      PageCode.handleScriptFailure(digest);

    // The workers of the pool load every script the page has loaded.
    if (ERTS.workerPool !== null) {
      ScriptRegistry.loadHandler = (script) =>
        ERTS.workerPool.addScript(
          script,
          ScriptRegistry.isOutdated(script.digest),
        );
    }

    ScriptRegistry.markRequested(InitialScripts.list());
    InitialScripts.track();

    PageCode.noteChunks(globalThis.Hologram.initialChunkDigests ?? []);

    PageCode.defineLoadedScripts();
  }

  static #onReady(callback) {
    if (
      document.readyState === "interactive" ||
      document.readyState === "complete"
    ) {
      callback();
    } else {
      document.addEventListener("DOMContentLoaded", function listener() {
        document.removeEventListener("DOMContentLoaded", listener);
        callback();
      });
    }
  }

  // The start's steps before the mount: the runtime's own setup and the restore of a snapshot.
  static async #setUp() {
    if (!$.#isInitiated) {
      await $.#init();
    }

    // When one of the document's own scripts fails the mount never comes (see
    // #loadInitialScripts), and the start has failed.
    ScriptRegistry.whenLoaded(InitialScripts.digests()).catch(() =>
      BootState.fail(),
    );

    const pageSnapshot = $.#documentSnapshot;
    $.#documentSnapshot = null;

    await BackForward.restoreStartSnapshot(pageSnapshot);
  }

  // Takes the history over from the browser and the shell, and returns the document's own entry (see
  // BackForward.takeOverPopstates).
  static #takeOverHistory() {
    // Before any popstate is handled, which looks the entry up in the list.
    BackForward.loadUntaggedEntries();

    window.addEventListener("popstate", BackForward.handlePopstateEvent);

    // The page on screen is the document's own, which a popstate taken over below leaves.
    BackForward.isPageAtLocation = true;

    // Right after the listener above, so that no popstate falls between the shell's records and
    // the listener.
    const documentEntry = BackForward.takeOverPopstates();

    // The page's URL is the address of the document's entry, or of the entry the browser went to
    // when the move is left to the page (see BackForward.takeOverPopstates).
    BackForward.pageUrl = documentEntry.isMoveHandled
      ? documentEntry.address
      : BackForward.entryUrl();

    BackForward.listenForEntryChange();
    BackForward.listenForPagehide();

    return documentEntry;
  }
}

const $ = Hologram;
