"use strict";

import ActionLock from "./action_lock.mjs";
import ActionQueue from "./action_queue.mjs";
import App from "./app.mjs";
import AssetPathRegistry from "./asset_path_registry.mjs";
import Bitstring from "./bitstring.mjs";
import Client from "./client.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Config from "./config.mjs";
import Debouncer from "./debouncer.mjs";
import Deserializer from "./deserializer.mjs";
import Dispatch from "./dispatch.mjs";
import ERTS from "./erts.mjs";
import ElementRefRegistry from "./element_ref_registry.mjs";
import EventListenerRegistry from "./event_listener_registry.mjs";
import EventListeners from "./event_listeners.mjs";
import GlobalRegistry from "./global_registry.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import HologramInterpreterError from "./errors/interpreter_error.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import IdentityBroadcast from "./identity_broadcast.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import Interpreter from "./interpreter.mjs";
import JsInterop from "./js_interop.mjs";
import LiveReload from "./live_reload.mjs";
import MemoryStorage from "./memory_storage.mjs";
import MountGate from "./mount_gate.mjs";
import PerformanceTimer from "./performance_timer.mjs";
import Renderer from "./renderer.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Serializer from "./serializer.mjs";
import ServerErrorOverlay from "./server_error_overlay.mjs";
import Sse from "./sse.mjs";
import Throttler from "./throttler.mjs";
import Type from "./type.mjs";
import UncaughtErrorOverlay from "./uncaught_error_overlay.mjs";
import Utils from "./utils.mjs";
import Vdom from "./vdom.mjs";

// Events
import ChangeEvent from "./events/change_event.mjs";
import ClickEvent from "./events/click_event.mjs";
import ClickOutsideEvent from "./events/click_outside_event.mjs";
import DragEvent from "./events/drag_event.mjs";
import DropEvent from "./events/drop_event.mjs";
import FocusEvent from "./events/focus_event.mjs";
import InputEvent from "./events/input_event.mjs";
import KeyboardEvent from "./events/keyboard_event.mjs";
import MouseEvent from "./events/mouse_event.mjs";
import PointerEvent from "./events/pointer_event.mjs";
import ReachEvent from "./events/reach_event.mjs";
import ResizeEvent from "./events/resize_event.mjs";
import ScrollEvent from "./events/scroll_event.mjs";
import SelectEvent from "./events/select_event.mjs";
import SubmitEvent from "./events/submit_event.mjs";
import TransitionEvent from "./events/transition_event.mjs";

import ManuallyPortedElixirApplication from "./elixir/application.mjs";
import ManuallyPortedElixirCldrLocale from "./elixir/cldr/locale.mjs";
import ManuallyPortedElixirCldrValidityU from "./elixir/cldr/validity/u.mjs";
import ManuallyPortedElixirCode from "./elixir/code.mjs";
import ManuallyPortedElixirException from "./elixir/exception.mjs";
import ManuallyPortedElixirFunctionClauseError from "./elixir/function_clause_error.mjs";
import ManuallyPortedElixirHologramJS from "./elixir/hologram/js.mjs";
import ManuallyPortedElixirHologramRouterHelpers from "./elixir/hologram/router/helpers.mjs";
import ManuallyPortedElixirIO from "./elixir/io.mjs";
import ManuallyPortedElixirKernel from "./elixir/kernel.mjs";
import ManuallyPortedElixirString from "./elixir/string.mjs";
import ManuallyPortedElixirStringTokenizer from "./elixir/string/tokenizer.mjs";
import ManuallyPortedElixirTask from "./elixir/task.mjs";
import ManuallyPortedElixirURI from "./elixir/uri.mjs";

// TODO: test
export default class Hologram {
  static #ETS_STORAGE_KEY = "hologram_ets";
  static #HISTORY_RELOAD_STORAGE_KEY = "hologram_history_reload";

  // A redirect can point at a page that redirects again, so a cycle would fetch forever without a
  // limit. Browsers stop at 20; this is lower because these hops are page renders, not lookups.
  static #MAX_REDIRECT_HOPS = 10;

  static #PAGE_SNAPSHOT_KEY_PREFIX = "hologram_page_snapshot_";

  // Starts every history entry id Hologram makes (see #newHistoryId).
  static #HISTORY_ID_PREFIX = "hologram-";

  // The session storage key of the note a document leaves when it reloads for a press found by
  // address (see #reloadEntry).
  static #RELOAD_NOTE_KEY = "hologram_reload_note";

  // The session storage key of the entries this tab left untagged (see untaggedEntries).
  static #UNTAGGED_ENTRIES_KEY = "hologram_untagged_entries";

  // Whether the last write of the list of entries the tab left untagged failed (see
  // #refreshUntaggedEntries).
  static #hasUntaggedEntriesWriteFailed = false;

  // Made public to make tests easier
  // How the start of the document went: "pending" until the first render finishes, "rendered"
  // from then on, "failed" when a step of the start raised before that - the setup in run(), the
  // mount or the first render - or one of the document's own scripts failed (see ScriptRegistry).
  // A render that finishes later moves "failed" to "rendered". A popstate waits for the start to
  // settle (see handlePopstateEvent).
  static bootState = "pending";

  // Made public to make tests easier
  // The callbacks waiting for the start to settle, called with the state it settled in and
  // dropped then.
  static bootStateWaiters = [];
  // The data layer's class (see data_layer.mjs), set by the runtime entry file of an app with a data
  // model and null for an app without one. Public because the entry file sets it.
  static dataLayer = null;

  // Made public to make tests easier
  // Epochs whose navigation failed before it could mount - nothing can ever answer for them.
  static deadEpochs = new Set();

  // Made public to make tests easier
  // The epoch of the page whose markup is on screen.
  static domEpoch = 0;

  // Made public to make tests easier
  // The id of the history entry the tab answers for, under which, with the page's URL (see
  // pageUrl), the page on screen is saved when it is left. Every entry Hologram makes carries one
  // as its history state. While the page on screen is that of a document whose own entry's id isn't
  // known (see initHistoryId), a new one where the browser has the Navigation API, and null
  // elsewhere.
  static historyId = null;

  // Made public to make tests easier
  // True from the start of a mount to the end of its first render. The registry arrives with every
  // struct's props empty and that render is what writes them, so no action may run before it. Set
  // and cleared by #mountPage.
  static isMounting = false;

  // Made public to make tests easier
  // Whether the address bar shows the URL the page on screen stands under. It doesn't from the
  // start of a popstate until the entry's page is shown, or stays: the browser has moved to the
  // entry and the page has not followed yet.
  static isPageAtLocation = false;

  // Made public to make tests easier
  // Whether the destination of the navigation in progress is on screen already, put there by the
  // interim patch in #showNewPage. That patch is where the page appears, so it is where focus is
  // settled, and the mount's render then has nothing of the kind to do. A history restore has no
  // interim patch - the left page stays up until the mount's render - so there the mount's render
  // is where the page appears. Cleared when a navigation starts and when a mount's render is done.
  static isPageShown = false;

  // Made public to make tests easier
  // Whether the browser has gone back or forward and the popstate that says so has not come yet.
  // Only a browser with the Navigation API tells (see listenForEntryChange).
  static isPopstateComing = false;

  // Made public to make tests easier
  // Whether a render is on the stack - its patch walking the live DOM, or its event bindings
  // being reconciled onto it. Set by render() alone: a patch made outside a render is not
  // covered, and has to keep a dispatch out by its own means.
  static isRendering = false;

  // Made public to make tests easier
  // Whether the page mounted last was mounted with the state the document was served with, read
  // from its boot data block. False when it was mounted with a navigation's state, or with a
  // snapshot's, as on a history restore. Set by #mountPage.
  static isServedStateMounted = false;

  // Made public to make tests easier
  // The navigations begun so far: every click on a link and every page an action puts, every page
  // loadNewPage is asked for, and every popstate. A page on its way - its fetch, a redirect's hop,
  // the frame it is shown in - is dropped when a navigation was begun after it, so that what the
  // visitor did last is what they get.
  static navigationCount = 0;

  // Made public to make tests easier
  // The identity period the page on screen was produced in (see IdentityTracker): the one its
  // server response arrived in, or for a restored page the one its snapshot answers for. The
  // page's snapshot is stamped with it.
  static pageIdentityPeriod = null;

  // Made public to make tests easier
  // The path the page on screen was shown under, as the address bar had it, with no query string
  // or fragment. An entry with no id is taken for the page's own only when it has this path (see
  // handlePopstateEvent). Read from the browser rather than built from the route, so that the
  // two compare whatever the path's encoding.
  static pagePath = null;

  // Made public to make tests easier
  // The path and query string the page on screen stands under, with no fragment. The page is saved
  // under it when the address bar shows another entry's already (see isPageAtLocation).
  static pageUrl = null;

  // Made public to make tests easier
  static prefetchedPages = new Map();

  // Made public to make tests easier
  // The epoch of the page the component registry answers for.
  static registryEpoch = 0;

  // Made public to make tests easier
  //
  // The entries a document left untagged with the id its page was given, since the browser had
  // left them before the runtime started (see initHistoryId), by the entry's key: the page's id and
  // the entry's address (see #entryAddress). The entry is tagged with the id once the browser returns to it, in this
  // document or a later one (see handlePopstateEvent and initHistoryId), and the entry goes from
  // the list. The list is kept in session storage, which belongs to the tab, and read into memory
  // once at the start (see loadUntaggedEntries), and every change is written through. An entry the
  // tab can't return to stays until the tab closes.
  static untaggedEntries = new Map();

  // Made public to make tests easier
  //
  // Whether the list of entries the tab left untagged may have changed in session storage since
  // it was read (see #refreshUntaggedEntries). Set when the page is hidden, after which the browser
  // can keep the document in its back/forward cache while other documents of the tab change the
  // list.
  static untaggedEntriesMayBeStale = false;

  // Made public to make tests easier
  static virtualDocument = null;

  static #deps = {
    Bitstring: Bitstring,
    ERTS: ERTS,
    ElementRefRegistry: ElementRefRegistry,
    HologramBoxedError: HologramBoxedError,
    HologramInterpreterError: HologramInterpreterError,
    Interpreter: Interpreter,
    MemoryStorage: MemoryStorage,
    Type: Type,
    Utils: Utils,
  };

  // In-memory cache for page snapshots (fastest access)
  static #pageSnapshots = new Map();

  // Component ids whose action is running asynchronously, each with the epoch of the page it
  // belongs to, from the action's start to the commit of its result. The queue waits for it on
  // that component only: the next action for the component reads its state, and the state it must
  // read is the one the running action is about to write. Other components' actions are not held -
  // an action never writes another component's struct, so there is nothing for them to wait for.
  // Emptied when the page is left: what was awaiting belongs to the page being left, and the
  // destination may hold the same cids.
  static #awaitingTargets = new Map();

  // The first page's boot data as parsed from the block the server wrote, held for the mount, which
  // reads its terms, and for a restore from a snapshot, which reads its data-layer fields. Null in a
  // document with no block.
  static #bootData = null;

  // The boot data block the boot data was read from, held until the first render takes it out of
  // the page (see #removeBootNodes). Null in a document with no block, and once it is removed.
  static #bootDataBlock = null;

  // The digests of the chunks this document was told of: the ones the document the server sent
  // carries and the ones requested since. A snapshot saves the loaded ones.
  static #chunkDigests = new Set();

  // The snapshot of the history entry this document was loaded for, found while the runtime was
  // starting and restored by run() once its chunks are in. Null when there is none to restore, and
  // once that is settled.
  static #documentSnapshot = null;

  static #isInitiated = false;

  // The epoch the next mount runs under and the count of changes of the logged-in user when that
  // epoch began: {epoch, actorKeyChanges}, noted where a navigation starts the epoch its page
  // mounts under (see #noteMountEpochStart). Null until a navigation notes one.
  static #mountEpochStart = null;

  // The change of user the last mount made, when it took up a page the server rendered for another
  // user: {epoch, before, after}, the mounted page's epoch, the count of changes of the logged-in
  // user when that epoch began and the count once the mount took in its data. What that page's own
  // scripts dispatched during the transition was stamped before the count moved, by the mount or by
  // the tab taking up the page's user while its code loaded, and still runs (see #isOfCurrentUser).
  // A pushed action isn't the page's own and isn't kept. Null when the user didn't change since the
  // epoch began.
  static #mountedUserChange = null;
  // Whether the document's load is the reload an earlier document made for a press found by
  // address, which is no move of its own (see #takeReloadNote).
  static #isNotedReload = false;

  // True while #runActions walks the queue. A running action can enqueue another one synchronously
  // (an event its own code fires on the DOM, a debounce flush), and that one is picked up by the
  // walk already on the stack rather than by a nested one, which would run it in the middle of its
  // parent.
  static #isRunningActions = false;

  // A navigation's mount data, held between #showNewPage and the mount. The two are not always
  // adjacent: when the destination's code has not loaded yet the mount runs from the bundle's
  // announcement instead, so the state waits here rather than being passed along.
  static #mountData = null;

  // The page a navigation in flight is to mount (see loadingPageModule()).
  static #loadingPageModule = null;

  static #pageModule = null;
  static #pageParams = null;

  // The action lock takes the running action's batch out of the slot and puts it back through the
  // data layer, and runs the queue once an action stops at Task.await/1.
  static {
    ActionLock.configure({
      putBatch: (batch) => Hologram.dataLayer?.resumeBatch(batch),
      takeBatch: () => Hologram.dataLayer?.suspendBatch(),
      wake: () => Hologram.#runActions(),
    });
  }
  // Made public to make tests easier
  static pendingJsInteropActions = [];

  // The popstates whose handler has not advanced the epoch yet. Until it does, the browser is on
  // the entry it went to while the history id still names the page being left, and nothing else
  // says a navigation is under way (see #isNavigationUnderWay).
  static #popstatesDeciding = 0;

  // Moved only by a popstate, since only a popstate changes the entry the browser is on. The latest
  // one is the one whose page the tab should end up showing.
  static #popstateCount = 0;

  // Made public to make tests easier
  //
  // Whether the move of the page snapshots in session storage to OPFS has started, which it does
  // once per document (see moveSessionSnapshots).
  static isSessionSnapshotMoveStarted = false;

  // Made public to make tests easier
  //
  // Whether the stored ETS tables have been read. Tables saved before that would be the empty ones,
  // written over the stored ones.
  static isEtsRestored = false;
  static #registeredPageModules = new Set();

  // The page that was asked for when the page this tab shows is an error page rendered in its
  // place, with its params. Null on any other page.
  static #requestedPage = null;

  // For each snapshot restore in flight, the chunks it waits for (see #loadSnapshotChunks).
  static #restoresInFlight = new Set();

  static #scrollPosition = null;

  // The lines of the server exception the page about to mount is shown for, which the server sends
  // only with an error page and only in dev and test. Held apart from the mount data, since a
  // document whose page is restored from a snapshot reads none, and its error page is shown for an
  // exception all the same.
  static #serverError = null;

  static #shouldLoadMountData = true;

  // Numbers the snapshots saved, in the order they were made (see #writePageSnapshot).
  static #snapshotSaveCount = 0;

  // For each snapshot key whose snapshot is on its way to OPFS, the write in flight. The key's next
  // write waits for it (see #queueSnapshotWrite).
  static #snapshotWrites = new Map();

  // For each snapshot key whose copy in session storage a save on beforeunload of this document
  // wrote, that save's number (see #writePageSnapshot). A copy an earlier document wrote has none.
  static #unloadSnapshotSaves = new Map();

  // Made public to make tests easier
  //
  // Asks the server who is logged in now, and loads the page afresh when that is another identity
  // than the one the tab knew. Run for a document the browser brings back from its back/forward
  // cache, which is exactly as it was left, page and runtime state included, while the identity
  // can have changed in the meantime: a logout in a document loaded after it, for one. A page for
  // a logged-in user is sent so that the browser keeps none, but an app can set its own caching,
  // and a page for no logged-in user is kept. With no answer the page stays as it is.
  static async checkIdentity() {
    const period = IdentityTracker.period;
    const identityTag = await Client.fetchIdentityTag();
    const heldTag = IdentityTracker.tag;
    const currentPeriod = IdentityTracker.observe(identityTag);

    // The channel opens again without a post (see IdentityBroadcast.resume).
    IdentityBroadcast.confirm(identityTag, {moved: identityTag !== heldTag});

    if (currentPeriod !== period) {
      Hologram.reloadBrowserLocation();
    }
  }

  // Made public to make tests easier
  //
  // Sets globalThis.Hologram.sync from the data model bundle, which a build with a data layer loads
  // next to the runtime (see Hologram.Compiler.build_data_model_js/1). The bundle cannot set it when
  // it runs: its terms are built with the runtime's classes, and it can run before the runtime does.
  // So it leaves a function behind and dispatches hologram:dataModelLoaded, and this calls the
  // function with the deps, whichever of the two scripts ran first. Resolves at once when the
  // runtime set the constants itself, which a build without a data layer does, to null.
  //
  // The document's async scripts hold back its load event, so a bundle that is not in when the
  // document has loaded never came: it could not be fetched, or the document names none. Rejected
  // then, rather than leaving the boot waiting in silence.
  static defineDataModel() {
    if (globalThis.Hologram.sync !== undefined) {
      return Promise.resolve();
    }

    return new Promise((resolve, reject) => {
      const settle = () => {
        document.removeEventListener("hologram:dataModelLoaded", settle);
        window.removeEventListener("load", settle);

        const define = globalThis.Hologram.pendingDataModel;

        if (define === undefined) {
          reject(
            new HologramRuntimeError("Failed to load the data model bundle"),
          );

          return;
        }

        delete globalThis.Hologram.pendingDataModel;

        try {
          define(Hologram.#deps);
          resolve();
        } catch (error) {
          reject(error);
        }
      };

      if (
        globalThis.Hologram.pendingDataModel !== undefined ||
        document.readyState === "complete"
      ) {
        settle();
      } else {
        document.addEventListener("hologram:dataModelLoaded", settle);
        window.addEventListener("load", settle);
      }
    });
  }

  // Public API for dispatching actions from JavaScript.
  // Converts plain JS values to Hologram types and schedules the action for execution.
  // Example: globalThis.Hologram.dispatchAction("increment", "page", {amount: 5})
  static dispatchAction(actionName, target, params = {}) {
    const action = Type.actionStruct({
      name: Type.atom(actionName),
      params: JsInterop.boxActionParam(params),
      target: Type.bitstring(target),
    });

    // Everything arriving here comes from script the page's own markup carries, so it belongs to
    // the page on screen - which during a transition is not yet the page the registry answers
    // for. The stamp is what lets it wait for that page's mount instead of resolving against the
    // page being left.
    Hologram.scheduleAction(action, $.domEpoch);
  }

  // Puts an action on the queue and runs the queue: a DOM event's dispatch, a timer scheduleAction
  // set, a command's reply, a server push. A mount and a render put their own actions on the queue
  // directly, through enqueueActionAfterDelay, since they run it themselves once they are done. An
  // action carries the epoch of the page it was reasoning about when it was created, and how many
  // times the logged-in user had changed by then, and #runActions compares both against where the
  // client has got to by the time the action reaches the head of the queue. A pushed action is
  // marked as such (see schedulePushedAction).
  static enqueueAction(
    action,
    epoch = $.registryEpoch,
    actorKeyChanges = $.#actorKeyChanges(),
    isPushed = false,
  ) {
    ActionQueue.enqueue(action, epoch, actorKeyChanges, isPushed);
    Hologram.#runActions();
  }

  // Puts an action the mount or a render brings on the queue: at once, or once its delay has
  // elapsed, like any delayed action. The queue is not run here - the mount and the render run it
  // themselves once they are done, and a delayed one enters through scheduleAction's timer, which
  // runs it.
  // Deps: [:maps.get/3]
  static enqueueActionAfterDelay(
    action,
    epoch = $.registryEpoch,
    actorKeyChanges = $.#actorKeyChanges(),
  ) {
    const delay = Erlang_Maps["get/3"](
      Type.atom("delay"),
      action,
      Type.integer(0),
    );

    if (Type.isInteger(delay) && Type.integerToNumber(delay) === 0) {
      ActionQueue.enqueue(action, epoch, actorKeyChanges);
    } else {
      Hologram.scheduleAction(action, epoch, actorKeyChanges);
    }
  }

  // This function is intentionally NOT async. Actions that use Task.await/1 return
  // a Promise, but we handle it with .then() instead of async/await. Making this
  // function async would wrap ALL errors (including from sync actions) in rejected
  // Promises, breaking ChromeDriver/Wallaby error detection which relies on the
  // synchronous "error" event. Async action errors are caught separately via the
  // "unhandledrejection" event listener in #init().
  //
  // Returns the promise of an asynchronous action, settled once its result has been processed - or
  // dropped, when the page it ran on has been left - so that a caller can wait for the commit. A
  // synchronous action returns nothing.
  // TODO: make private (tested implicitely in feature tests)
  // Deps: [:maps.get/2]
  static executeAction(
    action,
    epoch = $.registryEpoch,
    actorKeyChanges = $.#actorKeyChanges(),
  ) {
    // Before the target is looked up: the new user's page may be the one that holds it.
    if (Hologram.dataLayer?.isRenderedForPreviousUser) {
      $.#renderForNewUser();
    }

    const startTime = performance.now();

    // Profiling logs a line per call of an IR-encoded function and none for a compiled one, so a
    // benchmark that records timings would measure the logging. See #recordTiming().
    globalThis.Hologram.isProfilingEnabled = !Array.isArray(
      globalThis.Hologram.timings,
    );

    const name = Erlang_Maps["get/2"](Type.atom("name"), action);
    const params = Erlang_Maps["get/2"](Type.atom("params"), action);
    const target = Erlang_Maps["get/2"](Type.atom("target"), action);

    // getComponentModule() answers with plain null for a cid the registry does not hold, and null
    // reaching callNamedFunction faults on reading a module name off it - a raw TypeError naming
    // neither the cid nor the action, which handleUncaughtError drops because it isn't boxed.
    // An action reaches here only through #runActions, which runs it when its epoch is the
    // current one and the two epochs agree - so it was created while the registry answered for
    // the page it answers for now. A target that does not resolve is therefore a cid that page
    // never held, not a dispatch that outlived its own page - raised boxed, the way the error
    // overlay reads it.
    if (!ComponentRegistry.isCidRegistered(target)) {
      Interpreter.raiseArgumentError(
        `invalid action target, there is no component with CID: ${Interpreter.inspect(target)}`,
      );
    }

    // The target left the page, or the render above raised before it finished with the target.
    const isTargetForPreviousUser = ComponentRegistry.isForPreviousUser(target);

    if (isTargetForPreviousUser) {
      Renderer.refreshSessionUser(target);
    }

    // The last render computed the target's derived fields from the rows it saw, and a frame may
    // have changed them while its own render waits for an animation frame. And a target that left
    // the page is one no render reaches any more, while its state or the rows it reads can change.
    if (
      Hologram.dataLayer?.rowsChangedSinceRender() ||
      !ComponentRegistry.isDerivedCurrent(target)
    ) {
      try {
        Renderer.refreshDerived(target);
      } catch (error) {
        // A field that can't be computed for the new user doesn't stop the action, whether it's the
        // reason the page can't render (see #renderForNewUser) or the target left the page. The
        // fields the target holds can be the previous user's, so they go, and an action that reads
        // one raises.
        if (!isTargetForPreviousUser) {
          throw error;
        }

        ComponentRegistry.clearComponentDerived(target);
      }
    }

    const componentModule = ComponentRegistry.getComponentModule(target);
    const componentStruct = ComponentRegistry.getComponentStruct(target);
    const args = [name, params, componentStruct];

    const context = Interpreter.buildContext({
      module: componentModule,
      vars: {},
    });

    // An action's writes are one batch: opened here, sealed when it returns, discarded when it
    // raises. That is what makes "the writes of one action" need no bookkeeping from the app - a
    // DB verb writes to whichever batch is open, and there is one open only while an action runs.
    // The action names its own batch when it ends, rather than whatever the slot holds then.
    const batch = Hologram.dataLayer?.openBatch(target) ?? null;

    // The action holds the lock from here until it stops at Task.await/1 or ends, so no other
    // action's code runs inside it (see ActionLock). #runActions runs an action only while the lock
    // is free. Taken after the batch opens, so that an open that raises leaves no lock behind.
    const lock = ActionLock.acquire();
    lock.batch = batch;

    let resultComponentStruct;

    try {
      resultComponentStruct = Interpreter.callNamedFunction(
        componentModule,
        Type.atom("action"),
        Type.list(args),
        context,
      );
    } catch (error) {
      // Nothing half-done: an action that raises leaves no rows behind, and dropping the batch is
      // the whole of putting them back. The error goes on to handleUncaughtError as it always did.
      Hologram.dataLayer?.discardBatch(batch);
      ActionLock.end(lock);

      throw error;
    }

    if (resultComponentStruct instanceof Promise) {
      return resultComponentStruct.then(
        (resolved) => {
          try {
            $.#endAsyncAction(
              resolved,
              batch,
              componentStruct,
              componentModule,
              name,
              target,
              startTime,
              epoch,
              actorKeyChanges,
            );
          } finally {
            ActionLock.end(lock);
          }
        },
        (error) => {
          Hologram.dataLayer?.discardBatch(batch);
          ActionLock.end(lock);

          throw error;
        },
      );
    }

    try {
      Hologram.#processActionResult(
        resultComponentStruct,
        batch,
        componentStruct,
        componentModule,
        name,
        target,
        startTime,
        epoch,
        actorKeyChanges,
      );
    } finally {
      ActionLock.end(lock);
    }
  }

  // Made public to make tests easier
  static executeLoadPrefetchedPageAction(action, eventTargetNode) {
    const toParam = Hologram.#getToParam(action);
    const pagePath = Hologram.#buildPagePath(toParam);

    if ($.#isStopped()) {
      $.#loadAfresh($.#beginNavigation(), pagePath);
      return;
    }

    // A click that no pointer press came before - Enter on a focused link, a screen reader,
    // element.click() - finds nothing prefetched, and one whose press came long ago finds a stale
    // page, so the click fetches the page itself then. Its fetch is still on its way below, so the
    // click confirms the navigation and the fetch finishes it.
    Hologram.executePrefetchPageAction(action, eventTargetNode);

    const mapKey = Hologram.#buildPrefetchedPagesMapKey(
      eventTargetNode,
      pagePath,
    );

    const mapValue = Hologram.prefetchedPages.get(mapKey);

    if (mapValue.isPage === false) {
      // Handed to the browser, which takes over from any page still on its way.
      const navigation = $.#beginNavigation();

      Hologram.prefetchedPages.delete(mapKey);
      $.#loadAfresh(navigation, pagePath);
    } else if (mapValue.payload === null) {
      // The navigation begins at the click, while the page is still being fetched, so that going
      // back or forward meanwhile, or another click, takes over from it.
      mapValue.isNavigateConfirmed = true;
      mapValue.navigation = $.#beginNavigation();
    } else {
      Hologram.prefetchedPages.delete(mapKey);
      Hologram.loadNewPage(pagePath, mapValue.payload);
    }
  }

  // Made public to make tests easier
  static executePrefetchPageAction(action, eventTargetNode) {
    // The page will be loaded afresh rather than from what a prefetch would bring.
    if ($.#isStopped()) {
      return;
    }

    Hologram.#ensureDomNodeHasHologramId(eventTargetNode);

    const toParam = Hologram.#getToParam(action);
    const pagePath = Hologram.#buildPagePath(toParam);

    const mapKey = Hologram.#buildPrefetchedPagesMapKey(
      eventTargetNode,
      pagePath,
    );

    if (
      !Hologram.prefetchedPages.has(mapKey) ||
      Hologram.#isPrefetchPageTimedOut(mapKey)
    ) {
      // The page it replaces is never mounted, and its claim would otherwise be kept up to date
      // until the next mount.
      Hologram.#releasePrefetchClaim(Hologram.prefetchedPages.get(mapKey));

      Hologram.prefetchedPages.set(mapKey, {
        isNavigateConfirmed: false,
        isPage: true,
        pagePath: pagePath,
        payload: null,
        timestamp: Date.now(),
      });

      // A prefetch keeps whatever the server described, a page or a redirect, and acts on it only
      // once the user commits to going there - following a redirect on hover would fetch pages
      // nobody asked for.
      Client.fetchPage(
        toParam,
        (payload) => Hologram.handlePrefetchPageSuccess(mapKey, payload),
        () => Hologram.handlePrefetchPageNotPage(mapKey),
      );
    }
  }

  // Made public to make tests easier
  //
  // What a prefetch found instead of a page: a denial that has no error page, or a response the
  // page's middleware or init/3 wrote itself. The entry is kept rather than dropped, so that a click
  // hands the target straight to the browser instead of fetching it again.
  static handlePrefetchPageNotPage(mapKey) {
    const mapValue = Hologram.prefetchedPages.get(mapKey);

    if (typeof mapValue === "undefined") {
      return;
    }

    // A navigation begun after the click takes over (see executeLoadPrefetchedPageAction).
    if (mapValue.isNavigateConfirmed) {
      Hologram.prefetchedPages.delete(mapKey);

      if ($.navigationCount !== mapValue.navigation) {
        return;
      }

      $.#loadAfresh(mapValue.navigation, mapValue.pagePath);
    } else {
      mapValue.isPage = false;
    }
  }

  static handlePrefetchPageSuccess(mapKey, payload) {
    const mapValue = Hologram.prefetchedPages.get(mapKey);

    if (typeof mapValue === "undefined") {
      return;
    }

    // A prefetch made before the last mount, answering into an entry the same link made since: the
    // receipts its request claimed went with that mount, and the page mounted from them would lose
    // the ones the tab holds now. The entry's own fetch answers it.
    if (
      payload.claimedSubReceipts &&
      !App.subscriptionReceiptRegistry.claims.has(payload.claimedSubReceipts)
    ) {
      return;
    }

    Hologram.#releasePrefetchClaim(mapValue);

    // A navigation begun after the click takes over (see executeLoadPrefetchedPageAction).
    if (mapValue.isNavigateConfirmed) {
      Hologram.prefetchedPages.delete(mapKey);

      if ($.navigationCount === mapValue.navigation) {
        Hologram.loadNewPage(mapValue.pagePath, payload);
      } else {
        // Dropped for the later navigation, so no mount will take its claim.
        $.#releaseClaimOf(payload);
      }
    } else {
      mapValue.payload = payload;
    }
  }

  // Processes a UI event and returns a dispatch function that runs the resulting action or
  // command, or null when the binding is disabled or the event is ignored. The edge concerns
  // that must happen during the event itself - the disabled-binding check, the ignored-event
  // check, preventDefault, stopPropagation, and reading the event payload (the browser nulls
  // currentTarget once dispatch returns) - run synchronously here. Callers invoke the returned
  // dispatch immediately, or hand it to the debouncer so that only the dispatch is deferred
  // while preventDefault still takes effect on every event.
  // Deps: [:maps.get/2, :maps.get/3]
  static handleUiEvent(
    event,
    eventType,
    dispatchSpecDom,
    defaultTarget,
    allowDefault = false,
    stopPropagation = false,
    forcePreventDefault = false,
  ) {
    // The guard runs before preventDefault and stopPropagation, so a disabled binding leaves
    // native browser behavior fully untouched.
    if (Dispatch.isDisabled(dispatchSpecDom)) {
      return null;
    }

    // A binding that evaluates to true names no action: it is almost always $focused written as the
    // event it is one letter away from, which the build catches only when the value is a literal.
    // Nothing is said about false - whether it should disable the binding the way nil does is a
    // separate question - so it dispatches as it always did.
    if (Dispatch.isTrue(dispatchSpecDom)) {
      const hint =
        eventType === "focus" ? " - to control focus, use $focused" : "";

      throw new HologramRuntimeError(
        `an event binding evaluated to true, which is not an action or command name${hint}`,
      );
    }

    const eventImpl = Hologram.#getEventImplementation(eventType);

    if (eventImpl.isEventIgnored(event)) {
      return null;
    }

    // allowDefault is the binding's allow_default modifier: it opts this binding out of the
    // framework's preventDefault so the browser's native default proceeds. forcePreventDefault is
    // the binding's prevent_default modifier: it forces preventDefault even on events that allow
    // the default by design (above all keyboard events). Optional call: some event payloads are
    // not DOM events and have no preventDefault method, e.g. a resize binding's ResizeObserverEntry.
    if (forcePreventDefault || (!eventImpl.isDefaultAllowed && !allowDefault)) {
      event.preventDefault?.();
    }

    // stopPropagation is the binding's stop_propagation modifier: it stops the event from
    // bubbling past the bound element, so ancestor and document/window listeners do not fire.
    // Optional call: some event payloads are not DOM events and have no stopPropagation method,
    // e.g. a resize binding's ResizeObserverEntry.
    if (stopPropagation) {
      event.stopPropagation?.();
    }

    // Some events need a change made to them while their listener still runs, like the placeholder
    // data a drag needs to start in Firefox. It runs after the disabled and ignored checks, so a nil
    // binding leaves the event alone.
    eventImpl.prepareEvent?.(event);

    const eventParam = eventImpl.buildEventParam(event);
    const eventTarget = event.target;

    // The dispatch below can run later than the event that caused it - a debounce or a throttle
    // holds it, and a navigation can start in between - so the page the user acted on is recorded
    // now, while it is still the page on screen, and so is the logged-in user it was acting as.
    const epoch = $.domEpoch;
    const actorKeyChanges = $.#actorKeyChanges();

    return () => {
      const dispatch = Dispatch.fromSpecDom(
        dispatchSpecDom,
        defaultTarget,
        eventParam,
      );

      if (Dispatch.isAction(dispatch)) {
        switch (Hologram.#getActionName(dispatch)) {
          case "__load_prefetched_page__":
            return Hologram.executeLoadPrefetchedPageAction(
              dispatch,
              eventTarget,
            );

          case "__prefetch_page__":
            return Hologram.executePrefetchPageAction(dispatch, eventTarget);

          default: {
            const delay = Erlang_Maps["get/3"](
              Type.atom("delay"),
              dispatch,
              Type.integer(0),
            );

            // Enqueuing directly keeps an undelayed dispatch synchronous on a stable page - an
            // idle queue runs it at once - which is what lets a raising action reach the "error"
            // event the feature tests read.
            if (Type.isInteger(delay) && Type.integerToNumber(delay) === 0) {
              return Hologram.enqueueAction(dispatch, epoch, actorKeyChanges);
            } else {
              return Hologram.scheduleAction(dispatch, epoch, actorKeyChanges);
            }
          }
        }
      } else {
        // Only a page that has been left can dispatch a command while a transition is open. The
        // markup a navigation patches in carries no bindings until the mount's first render wires
        // them, so every binding live in that time is the left page's: after a history restore
        // has moved the registry on, and through the mount that follows it, up to the render that
        // replaces the left page's markup. Sent then, the command would name the left page's
        // components to the page the registry answers for - so it is dropped, as the queue drops
        // an action whose page has been left.
        if (
          $.#hasPageBeenLeft(epoch) ||
          $.domEpoch !== $.registryEpoch ||
          $.isMounting
        ) {
          console.warn(
            "Hologram: dropped a command dispatched on a page that has been left:",
            Interpreter.inspect(
              Erlang_Maps["get/2"](Type.atom("name"), dispatch),
            ),
          );
        } else if (!$.#isOfCurrentUser(epoch, actorKeyChanges)) {
          // A debounce or a throttle held it while someone logged in or out. The server would run
          // it as the new user, with what the previous one typed.
          console.warn(
            "Hologram: dropped a command that was waiting to be sent when the logged-in user changed:",
            Interpreter.inspect(
              Erlang_Maps["get/2"](Type.atom("name"), dispatch),
            ),
          );
        } else {
          Client.sendCommand(dispatch, epoch);
        }
      }
    };
  }

  // Records an uncaught boxed error and puts it in the page.
  //
  // Nothing is written to the console here: the error carries the whole report
  // as its message, so the entry the browser writes for an error nobody caught
  // holds the Elixir frames and the JavaScript stack below them - one entry,
  // and its stack stays the structured one the devtools resolve through the
  // bundle's source maps.
  static handleUncaughtError(error) {
    if (!(error instanceof HologramBoxedError)) {
      return;
    }

    // Read by the feature test helpers, which assert against the error the
    // page last raised. Both parts are taken as the error derived them, so an
    // error that failed to derive is still reported, with the fault named.
    GlobalRegistry.set("lastBoxedError", {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      module: error.type,
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      message: error.text,
    });

    if (globalThis.Hologram.config.errorOverlay) {
      UncaughtErrorOverlay.show(error);
    }
  }

  // Made public to make tests easier
  //
  // Whether the browser loaded this document by going back or forward to its history entry. The
  // answer describes how the document was loaded, not the navigations within it, which the
  // History API makes without the browser recording a new type, so it means something only while
  // the document starts. A browser that keeps no record of it answers no.
  static isBackForwardLoad() {
    const entry = $.#navigationTiming();

    if (entry !== undefined) {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      return entry.type === "back_forward";
    }

    // Older browsers record it only through the deprecated API.
    return (
      performance.navigation !== undefined &&
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      performance.navigation.type === PerformanceNavigation.TYPE_BACK_FORWARD
    );
  }

  // Made public to make tests easier
  //
  // Whether the snapshot of the history entry a new document is loaded for can be restored into
  // it: only when the document was loaded by Back or Forward; only for the identity the server
  // has just rendered the document for, since a snapshot taken for another can hold another
  // user's state; and only into the page and the code it was taken with, in every build, as a
  // snapshot that does not fit mounts from the state the server has just rendered instead. The code
  // is the document's: its page bundle, runtime, data model and chunks, whose digests the boot data
  // holds, so a snapshot from before a deploy that changed any of them is passed over. The snapshot is the one
  // found under the URL the document was loaded under (see #getPageSnapshot). A Back or Forward load
  // the server redirected has none to restore: in Chrome and Firefox it carries no id to look one up
  // under.
  //
  // Any other load that finds the entry's id renders what the server has just sent: a reload, or
  // a link or location.assign() to the URL the tab already shows, which Chrome makes a load of the
  // same entry with its state kept.
  //
  // A snapshot with no identity tag is passed over too: it was taken before snapshots were tagged,
  // or after the identity changed under its page, and can hold anyone's state. So the first Back
  // past a reload or an external site after an upgrade renders the page fresh, once.
  static isDocumentSnapshotRestorable(pageSnapshot, isBackForwardLoad) {
    return (
      pageSnapshot !== null &&
      isBackForwardLoad &&
      IdentityTracker.isCurrentTag(pageSnapshot.identityTag) &&
      $.#isSnapshotOfDocumentPage(pageSnapshot) &&
      LiveReload.snapshotMatches(
        pageSnapshot,
        globalThis.Hologram.initialPageDigest,
        $.#runtimeDigest(),
        $.#dataModelBundleDigest(),
        $.#chunksDigest(),
      )
    );
  }

  // Made public to make tests easier
  //
  // Takes the page the server described, or where it says to go instead. A redirect is followed by
  // asking for the page it names, so only the page actually arrived at is mounted and only its path
  // enters history - the same trail a browser leaves, where the pages passed through on the way are
  // not places the user can go back to.
  //
  // The page goes into a new history entry, unless the id of an entry is given: that entry exists
  // already (the browser went back or forward to it) and the page is shown in its place.
  static async loadNewPage(
    pagePath,
    payload,
    hopCount = 0,
    historyEntryId = null,
  ) {
    const navigation = $.#beginNavigation();

    // Asked for before the server stopped serving the tab, and answered after (see #loadAfresh).
    // Ahead of the identity's check below, which waits for the server.
    if ($.#isStopped()) {
      return $.#loadAfresh(navigation, pagePath, historyEntryId !== null);
    }

    // Ahead of the redirect's check, since where a kept redirect leads was the server's answer for
    // the previous identity too.
    if ($.#isOfEndedIdentity(payload)) {
      $.#releaseClaimOf(payload);

      return $.#fetchForCurrentIdentity(
        payload,
        pagePath,
        hopCount,
        historyEntryId,
        navigation,
      );
    }

    // The page it leads to is fetched with a claim of its own.
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    if (payload.type === "redirect") {
      $.#releaseClaimOf(payload);

      return Hologram.#followRedirect(
        payload,
        hopCount,
        historyEntryId,
        navigation,
      );
    }

    const pageModule = Deserializer.deserialize(payload.pageModule);

    // The tab holds this page's code from an earlier visit, and a live reload has rebuilt it since.
    // Running the held copy would show the page as it was before the edit, so the browser loads
    // the page afresh instead.
    if (LiveReload.holdsOldPageBundle(pageModule, payload.pageDigest)) {
      return $.#loadAfresh(navigation, pagePath, historyEntryId !== null);
    }

    // A page going into an entry the browser went to saves nothing here: the page being left was
    // saved when the browser left its entry.
    let savedUrl = null;

    if (historyEntryId === null) {
      const saving = $.#savePageSnapshot();
      savedUrl = $.pageUrl;

      await saving;
    }

    window.requestAnimationFrame(() => {
      // A navigation begun since takes over: another page asked for, or the browser gone back or
      // forward. Showing this page now would undo what the visitor did last, and the entry it was
      // meant for may not be the browser's any more.
      if ($.navigationCount !== navigation) {
        $.#releaseClaimOf(payload);
        return;
      }

      // The server can have stopped serving the tab while the snapshot was saved or the frame was
      // awaited, and the page then loads afresh like any other (see #loadAfresh).
      if ($.#isStopped()) {
        $.#loadAfresh(navigation, pagePath, historyEntryId !== null);
        return;
      }

      // The identity can have changed while the snapshot was saved or the frame was awaited.
      if ($.#isOfEndedIdentity(payload)) {
        $.#releaseClaimOf(payload);

        $.#fetchForCurrentIdentity(
          payload,
          pagePath,
          hopCount,
          historyEntryId,
          navigation,
        );

        return;
      }

      // App code can have changed the left page's URL since it was saved, and Back looks for its
      // snapshot under the URL its entry has. Waiting for this save would hold the new page back. When
      // the document is left right after, the write to OPFS can be lost, and a Back to the entry from
      // another document renders its page fresh.
      if (
        historyEntryId === null &&
        $.isPageAtLocation &&
        $.#entryUrl() !== savedUrl
      ) {
        $.#savePageSnapshot();
      }

      // The entry's id is taken in the frame that shows the page. Until then the page being left
      // is on screen, and a popstate meanwhile saves it under its own entry's id, or takes an
      // entry the browser makes for a jump to a #fragment for it (see handlePopstateEvent).
      $.historyId = historyEntryId ?? $.#newHistoryId();

      // Before the destination appears, so that the focus its appearance settles leaves the
      // focused element scrolled into view, as on a document load, rather than being scrolled
      // back off screen.
      window.scrollTo(0, 0);
      Hologram.#showNewPage(payload);

      if (historyEntryId === null) {
        history.pushState($.historyId, null, pagePath);
      } else {
        // A redirect can have led to another path than the one the entry held.
        history.replaceState($.historyId, null, pagePath);
      }

      $.pagePath = window.location.pathname;
      $.#markPageAtLocation();
    });
  }

  // Made public to make tests easier
  //
  // Reads the list of entries the tab left untagged (see untaggedEntries) into memory. A browser
  // that denies the page storage access holds none.
  static loadUntaggedEntries() {
    $.#hasUntaggedEntriesWriteFailed = false;
    $.untaggedEntriesMayBeStale = false;

    try {
      const untaggedEntries = JSON.parse(
        sessionStorage.getItem($.#UNTAGGED_ENTRIES_KEY) ?? "{}",
      );

      $.untaggedEntries = new Map(Object.entries(untaggedEntries));
    } catch {
      $.untaggedEntries = new Map();
    }
  }

  // Made public to make tests easier
  //
  // Hands the navigation to the browser instead of doing it in the app, which is how Hologram answers
  // anything it does not mount itself: a target outside the app, or a response a page's middleware
  // or init/3 wrote itself. The browser then gets the same answer a typed-in URL would have got,
  // address bar and history included: the document is loaded afresh and a history entry is added.
  static navigateBrowserTo(url) {
    window.location.assign(url);
  }

  // The module of the page this tab shows, as the last mount or restore set it.
  static pageModule() {
    return Hologram.#pageModule;
  }

  // The module of the page a navigation in flight is to mount, which hasn't mounted or been
  // restored since, or null.
  static loadingPageModule() {
    return Hologram.#loadingPageModule;
  }

  // Made public to make tests easier
  //
  // What a snapshot is kept under, in memory and in storage. The URL goes in as a hash, since the
  // name of an OPFS file can't hold a slash and its length is limited.
  static pageSnapshotKey(historyId, url) {
    return `${$.#PAGE_SNAPSHOT_KEY_PREFIX}${historyId}_${$.#hash(url)}`;
  }

  // Made public to make tests easier
  // Deps: [:maps.get/2, :maps.get/3, :maps.put/3]
  static queueActionsFromServerInits() {
    for (const [cid, entry] of Type.mapEntries(ComponentRegistry.entries)) {
      const componentStruct = Erlang_Maps["get/2"](Type.atom("struct"), entry);

      const nextAction = Erlang_Maps["get/3"](
        Type.atom("next_action"),
        componentStruct,
        Type.nil(),
      );

      if (!Type.isNil(nextAction)) {
        ComponentRegistry.clearNextAction(cid);

        let actionWithTarget = nextAction;

        if (
          Type.isNil(
            Erlang_Maps["get/3"](Type.atom("target"), nextAction, Type.nil()),
          )
        ) {
          actionWithTarget = Erlang_Maps["put/3"](
            Type.atom("target"),
            cid,
            nextAction,
          );
        }

        Hologram.enqueueActionAfterDelay(actionWithTarget, $.registryEpoch);
      }
    }
  }

  // Made public to make tests easier
  static queueSelfEchoes(selfEchoes) {
    for (const action of Type.listItems(selfEchoes)) {
      Hologram.enqueueActionAfterDelay(action, $.registryEpoch);
    }
  }

  // Reads the boot data block the server wrote into the first page: a script element of type
  // application/json, which the browser never runs, so the policy never checks it. The runtime
  // checks it instead. In a document with a nonce it takes only the block carrying that nonce, read
  // through the property, since a policy sent in a header blanks the attribute. An element injected
  // into the page cannot carry the nonce, so a forged block is passed over rather than read. A
  // document without a nonce has no policy, and takes the one block there is.
  //
  // The plain fields go on globalThis.Hologram, under the names the rest of the runtime reads them
  // by. A document with no block, which a test document is, sets nothing and holds no boot data.
  //
  // Made public to make tests easier
  static readBootData() {
    $.#bootData = null;
    $.#bootDataBlock = null;
    $.#serverError = null;

    const blocks = Array.from(
      document.querySelectorAll(
        'script[type="application/json"]#hologram-boot-data',
      ),
    );

    if (blocks.length === 0) {
      return;
    }

    const block =
      App.cspNonce === null
        ? blocks[0]
        : blocks.find(
            (element) =>
              element.nonce === App.cspNonce && $.#isNonceable(element),
          );

    if (block === undefined) {
      throw new HologramRuntimeError(
        "The page's boot data could not be read: no boot data block carries the document's nonce",
      );
    }

    const bootData = JSON.parse(block.textContent);

    globalThis.Hologram.assetManifest = bootData.assetManifest;
    globalThis.Hologram.chunksDigest = bootData.chunksDigest;
    globalThis.Hologram.csrfToken = bootData.csrfToken;
    globalThis.Hologram.identityTag = bootData.identityTag;
    globalThis.Hologram.initialChunkDigests = bootData.chunks;
    globalThis.Hologram.initialPageDigest = bootData.pageDigest;
    globalThis.Hologram.instanceId = bootData.instanceId;
    globalThis.Hologram.replicaId = bootData.replicaId;
    globalThis.Hologram.replicaToken = bootData.replicaToken;
    globalThis.Hologram.userSeal = bootData.userSeal;

    $.#bootData = bootData;
    $.#bootDataBlock = block;
    $.#serverError = bootData.serverError ?? null;
  }

  // Made public to make tests easier
  //
  // Starts the identity tracker on the identity the server rendered the document for, and the seal
  // of its user, from the boot data: the responses that follow are compared with it.
  static initIdentity() {
    IdentityTracker.init(
      globalThis.Hologram.identityTag,
      globalThis.Hologram.userSeal,
    );
  }

  // Made public to make tests easier
  //
  // Loads the document afresh in the history entry the tab is on, whatever its URL holds. Unlike
  // replaceBrowserLocation() with the URL the address bar shows, this also loads an entry whose URL
  // has a fragment, which a replace treats as a jump within the document.
  static reloadBrowserLocation() {
    window.location.reload();
  }

  // Made public to make tests easier
  //
  // Reloads the document into the entry the tab is on, for a Back or Forward the runtime can't carry
  // out (see #reloadEntry). The browser records this as a plain reload, which renders the page
  // afresh, and leaving that page would then save it over the entry's snapshot. So the entry is
  // noted for the next document (see wasReloadedForHistoryEntry).
  static reloadHistoryEntry() {
    try {
      if (typeof history.state === "string") {
        sessionStorage.setItem(
          $.#HISTORY_RELOAD_STORAGE_KEY,
          $.#historyReloadMarker(),
        );
      }
    } catch {
      // Without storage the entry's page renders afresh.
    }

    Hologram.reloadBrowserLocation();
  }

  // Made public to make tests easier
  //
  // Whether the document before this one reloaded into the entry the tab is on, for a Back or
  // Forward it couldn't show itself. The URL has to match too, since app code can push entries of
  // its own with the id of the page's, and the note is for only one of them. Answers once.
  static wasReloadedForHistoryEntry() {
    try {
      const entry = sessionStorage.getItem($.#HISTORY_RELOAD_STORAGE_KEY);

      sessionStorage.removeItem($.#HISTORY_RELOAD_STORAGE_KEY);

      return entry !== null && entry === $.#historyReloadMarker();
    } catch {
      return false;
    }
  }

  // Made public to make tests easier
  static render() {
    const startTime = performance.now();

    // A synchronous DOM event can reach a dispatch from inside this render: removing the element
    // that has focus makes the browser fire focusout before the removal returns, and the document
    // listener flushes that element's pending debounced dispatches there and then. An action
    // running at that point renders into a tree this render is still walking, and the two renders
    // leave the DOM and the virtual document describing different pages. While this flag is set a
    // dispatch waits instead of running.
    $.isRendering = true;

    // What this render computes the derived fields from is the rows as they stand now.
    Hologram.dataLayer?.markRendered();

    try {
      // On a full document load there is no previous render to diff against, only the page the
      // server sent. That page is on screen already, and the browser applied its autofocus, so
      // this render settles no focus.
      const isBootRender = Hologram.virtualDocument === null;

      // The page on screen is a render of the state the document was served with. When the page
      // mounted with other state, a snapshot's on a history restore, the mirror is built from a
      // render of the served state, so that it matches what the server sent, and the patch then
      // goes from there to the mounted state's render. Rendered before the page's own render,
      // since each render resets the bindings it collects.
      const servedVirtualDocument =
        isBootRender && !$.isServedStateMounted && $.#bootData !== null
          ? $.#renderServedPage()
          : null;

      const newVirtualDocument = Renderer.renderPage(
        Hologram.#pageModule,
        Hologram.#pageParams,
      );

      // A page appears either with a navigation's interim patch, which settles focus itself (see
      // #showNewPage), or with the mount's first render, as after a history restore. The boot
      // render is a mount too, but its page appeared with the document.
      Renderer.isPageArrival = $.isMounting && !$.isPageShown && !isBootRender;
      Renderer.resetFocusCandidates();

      // On a full document load the old side is built by mirroring a render onto the page the
      // server sent: this render, or the served state's when the page mounted with other state.
      // The patch then adopts those nodes instead of recreating the whole page.
      if (isBootRender) {
        // Phoenix's live reload iframe and the nodes the runtime renders for the first load only
        // are taken out before the mirror reads the page (see LiveReload.removePhoenixReloader()
        // and #removeBootNodes()).
        LiveReload.removePhoenixReloader();
        $.#removeBootNodes();

        Hologram.virtualDocument = Vdom.mirror(
          servedVirtualDocument ?? newVirtualDocument,
          document.documentElement,
        );
      }

      Hologram.virtualDocument = Vdom.patchVirtualDocument(
        Hologram.virtualDocument,
        newVirtualDocument,
      );

      // renderPage() collected this render's <window>/<document> bindings into
      // Renderer.listenerBindings, its capture-phase drag listeners into Renderer.dragBindings, and
      // its deferred element bindings (reach, resize) into Renderer.reachBindings and
      // Renderer.resizeBindings. Now that the DOM is patched, reconcile them into real listeners on
      // their targets. The deferred bindings are resolved here because their target is a live DOM
      // element, which exists only after patch. Each resolve also drops a binding whose once modifier
      // has fired (for the drag bindings, a <window>/<document> drop target whose $drop bindings have
      // all fired), so reconcile tears it down. A navigation has already detached the previous
      // page's listeners at its boundary, so a mount's reconcile attaches against an empty
      // registry: every mount attaches fresh, and no listener's private state crosses from one
      // page to the next.
      EventListenerRegistry.reconcile([
        ...Renderer.resolveDragBindings(),
        ...Renderer.resolveListenerBindings(),
        ...Renderer.resolveReachBindings(),
        ...Renderer.resolveResizeBindings(),
      ]);

      // A ref names the element this render put under it, which exists only now that the DOM is
      // patched.
      ElementRefRegistry.replace(
        Renderer.resolveRefBindings(),
        Hologram.pageModule(),
      );

      // Reach listeners persist across renders, so reconcile alone does not re-run them. Recheck them
      // now that the DOM is patched, so each re-syncs the children it watches and recomputes - firing
      // again as content this render added extends or fills the container.
      EventListeners.recheckScrollEdges();

      // Focus moves while the render flag is still set. Its own focus and blur events reach no
      // $focus or $blur binding (see FocusEvent.isRuntimeFocusChange), but what else a move sets
      // off - the focusout flush of pending debounced dispatches, a change event of a field that
      // loses focus - dispatches into the queue, which holds until the render is done.
      Renderer.settleFocus(isBootRender);

      if ($.bootState !== "rendered") {
        $.#settleBoot("rendered");
      }
    } catch (error) {
      $.#failBoot();
      throw error;
    } finally {
      // A template expression is app code and can raise, so the flag is cleared on the way out
      // either way. Leaving it set would silence every dispatch from here on.
      $.isRendering = false;
    }

    $.#recordTiming({kind: "render", ms: performance.now() - startTime});

    console.log("Hologram: page rendered in", PerformanceTimer.diff(startTime));

    // Over the page rather than in it: what the data layer puts in front of the person is its own
    // element, which the patch above leaves alone. Reached only when the render finished, like the
    // queue below.
    Hologram.dataLayer?.rendered();

    // Run after the reconcile above rather than straight after the patch: a waiting action
    // renders, and a render collects the page's <window>/<document> bindings into
    // Renderer.listenerBindings. Running one earlier would leave this render reconciling the
    // other render's bindings.
    //
    // Reached only when the render finished. A render that raised left the DOM and the virtual
    // document describing different pages, and running the queue against that repairs nothing -
    // it waits for the next render that finishes.
    Hologram.#runActions();
  }

  // Made public to make tests easier
  //
  // Hands the navigation to the browser like navigateBrowserTo() does, for a page that was being
  // loaded into the history entry the tab is on: the document is loaded afresh in that entry, and
  // none is added.
  static replaceBrowserLocation(url) {
    window.location.replace(url);
  }

  // Fetches the chunks with the given digests, unless the document has them (see ScriptRegistry).
  // A chunk holds code of struct types that no bundle carries, their struct functions and their
  // protocol implementations, and is named when a value of such a type, or the type's module, is
  // on its way to the browser.
  static requestChunks(digests) {
    digests.forEach((digest) => $.#chunkDigests.add(digest));

    ScriptRegistry.request(
      digests.map((digest) => ({
        digest: digest,
        path: $.#chunkBundlePath(digest),
      })),
    );
  }

  // The module of the page asked for when this tab shows an error page in its place, else null.
  static requestedPageModule() {
    return Hologram.#requestedPage?.pageModule ?? null;
  }

  // Made public to make tests easier
  //
  // Restores the given snapshot into the document it was found for, before the document's mount.
  static restoreDocumentSnapshot(pageSnapshot) {
    $.registryEpoch = Math.max($.domEpoch, $.registryEpoch) + 1;
    // The snapshot's tag matched the identity this document was rendered for (see
    // isDocumentSnapshotRestorable), so its state belongs to this document's first period.
    $.#restorePageSnapshot(pageSnapshot, IdentityTracker.documentPeriod);

    // The mount after a restore reads no mount data, which is where a page's bundle digest is
    // recorded, so this document's is recorded here: the snapshot it saves on leaving is stamped
    // with it.
    LiveReload.recordPageBundle(
      pageSnapshot.pageModule,
      globalThis.Hologram.initialPageDigest,
    );

    $.#ingestBootData();

    // After the ingest, which lets go of the answers kept before it.
    $.#restoreAnswers(pageSnapshot);
  }

  // Made public to make tests easier
  //
  // Takes in the client ETS tables a document stored on leaving, when they were stored for the
  // identity this document was rendered for (see #adoptStoredEts).
  static async restoreEts() {
    await $.#readStoredEts();

    $.isEtsRestored = true;
  }

  static run() {
    Hologram.#onReady(async () => {
      try {
        await $.#setUp();
      } catch (error) {
        $.#failBoot();
        throw error;
      }

      $.mountDocument();
    });
  }

  // Made public to make tests easier
  //
  // The document's first mount, of the snapshot the start restored (see restoreStartSnapshot), or
  // of the state the server rendered the page with, which the document carries.
  static mountDocument() {
    Hologram.#mountWhenReady(false);
  }

  // Made public to make tests easier
  //
  // Keeps the page's URL current when app code changes the address bar's without a popstate. A
  // save sees such a change by itself, but the first save after it can be the one a Back makes, when
  // the address bar shows the other entry's URL already. A browser without the Navigation API
  // doesn't tell, and there that save goes under the URL the page had before the change. A later
  // Back or Forward to the entry then finds nothing under its URL, or, where the entry had that URL
  // before or gets it again, a snapshot of another state of the page.
  //
  // With the Navigation API too, nothing is saved for the URL the page leaves when app code pushes
  // an entry, since app code can change the page's state before the push or after it. When there
  // is an earlier save under that URL, it's what a Back from a later document restores.
  //
  // A Back or Forward is told here before its popstate. A popstate listener of the app's that runs
  // before Hologram's can change the URL of the entry the browser went to, which is not the page's.
  // One that stops the event keeps Hologram from hearing of it, and then changes of the URL are
  // missed until the next popstate that comes or the next page shown.
  static listenForEntryChange() {
    globalThis.navigation?.addEventListener("currententrychange", (event) => {
      if (event.navigationType === "traverse") {
        $.isPopstateComing = true;
      } else if (
        event.navigationType === "push" ||
        event.navigationType === "replace"
      ) {
        $.#refreshPageUrl();
      }
    });
  }

  // The start's steps before the mount: the runtime's own setup and the restore of a snapshot.
  static async #setUp() {
    if (!Hologram.#isInitiated) {
      await Hologram.#init();
    }

    // When one of the document's own scripts fails the mount never comes (see #init), and the start
    // has failed.
    ScriptRegistry.whenLoaded($.#initialScriptDigests()).catch(() =>
      $.#failBoot(),
    );

    const pageSnapshot = $.#documentSnapshot;
    $.#documentSnapshot = null;

    await $.restoreStartSnapshot(pageSnapshot);
  }

  // Made public to make tests easier
  //
  // A snapshot can need more chunks than the server rendered the page with. It is restored once
  // they are in. When one cannot be had the snapshot is passed over, and the page mounts from the
  // state the server has just rendered, which the document carries.
  //
  // A start one of whose own scripts failed has failed, and restores nothing: its mount never
  // comes, and the epoch recorded dead for it (see handleScriptFailure) is the one it has, which a
  // restore would move past. Checked before the chunks are asked for, so that a chunk of the
  // document's that failed is not fetched again for the snapshot, and after they are in, for a
  // script that failed while they loaded.
  static async restoreStartSnapshot(pageSnapshot) {
    const isRestorable =
      pageSnapshot !== null &&
      !ScriptRegistry.hasFailed($.#initialScriptDigests()) &&
      (await $.#loadSnapshotChunks(pageSnapshot)) &&
      !ScriptRegistry.hasFailed($.#initialScriptDigests());

    // The snapshot was taken for the identity the document was rendered for, which can have
    // changed while its chunks loaded. Its state would go in under a period that has ended. App code
    // can have changed the URL since the snapshot was found, and it is of the page under the old one.
    // A Back or Forward waiting for the first render (see handlePopstateEvent) has moved the address
    // bar on already, and the snapshot is restored all the same: the page is the document's own until
    // that popstate leaves it, and leaving it saves it over the entry's snapshot.
    if (
      isRestorable &&
      (pageSnapshot.url === $.#entryUrl() || $.bootStateWaiters.length > 0) &&
      IdentityTracker.isCurrent(IdentityTracker.documentPeriod)
    ) {
      $.restoreDocumentSnapshot(pageSnapshot);
    }
  }

  // Made public to make tests easier
  //
  // Moves the page snapshots in session storage to OPFS, one after the other. Session storage is
  // small and only hands a page over from one document to the next, and with a key per URL, every
  // URL an entry had when its document was left keeps a copy. Stops at the first write that fails,
  // which leaves the rest to the next document.
  //
  // A duplicated tab, or one a page opened, starts with a copy of the other tab's session storage,
  // and both tabs write to the same files. So a copy moved here can take the place of one the other
  // tab saved later.
  static async moveSessionSnapshots() {
    let snapshotKeys;

    // A browser that denies the page storage access throws on any use of session storage. There is
    // nothing to move then.
    try {
      snapshotKeys = Object.keys(sessionStorage).filter((key) =>
        key.startsWith($.#PAGE_SNAPSHOT_KEY_PREFIX),
      );
    } catch {
      return;
    }

    for (const snapshotKey of snapshotKeys) {
      const isDone = await $.#queueSnapshotWrite(snapshotKey, () =>
        $.#moveSessionSnapshot(snapshotKey),
      );

      if (!isDone) {
        return;
      }
    }
  }

  // Made public to make tests easier
  //
  // Stores the client ETS tables for the next document. They live for the whole document and can
  // hold what any identity it was in put in them, so they are stamped with the document's
  // identity only while its first period lasts (see IdentityTracker.tagFor).
  static async saveEts() {
    const storageKey = $.#ETS_STORAGE_KEY;

    const serializedEts = Serializer.serialize(
      {
        identityTag: IdentityTracker.tagFor(IdentityTracker.documentPeriod),
        tables: ERTS.ets,
      },
      "client",
    );

    // Save to session storage first (guaranteed to complete synchronously)
    try {
      sessionStorage.setItem(storageKey, serializedEts);
    } catch (error) {
      console.error("Failed to save ETS to session storage:", error);
    }

    // Then try OPFS (async, may not complete before page unload on beforeunload)
    try {
      const root = await navigator.storage.getDirectory();
      const fileHandle = await root.getFileHandle(storageKey, {create: true});
      const writable = await fileHandle.createWritable();
      await writable.write(serializedEts);
      await writable.close();

      // Successfully saved to OPFS, clear session storage
      sessionStorage.removeItem(storageKey);
    } catch (opfsError) {
      console.error("Failed to save ETS to OPFS:", opfsError);
      // Session storage still has the data as fallback
    }
  }

  // Runs the action once its delay has elapsed. The timer's callback is a new task, so the browser
  // can paint before the action runs, with no delay too.
  // Deps: [:maps.get/3]
  // The stamp is the page the action belongs to, which every caller knows better than this
  // default does: a DOM dispatch passes the displayed page's epoch, a next action its parent's,
  // and a pushed action the page it was sent to (see schedulePushedAction). The count of changes of
  // the logged-in user is read when the action is scheduled, not when the timer fires, so an action
  // whose user changed during the delay is dropped rather than run as the new one. A pushed action
  // stays marked as such on the queue (see schedulePushedAction).
  static scheduleAction(
    action,
    epoch = $.registryEpoch,
    actorKeyChanges = $.#actorKeyChanges(),
    isPushed = false,
  ) {
    const delay = Erlang_Maps["get/3"](
      Type.atom("delay"),
      action,
      Type.integer(0),
    );

    setTimeout(() => {
      Hologram.enqueueAction(action, epoch, actorKeyChanges, isPushed);
    }, Type.integerToNumber(delay));
  }

  // Schedules an action the server pushed: a command reply's next action or self echo, or an action
  // or a broadcast that came over SSE. Such an action can carry a value of a struct type, or the
  // type's module, whose struct functions and protocol implementations the tab has not loaded, and
  // must not run before the chunks that hold them are in. The server names those chunks, by digest.
  //
  // The wait happens here, before the action queue, since an action still waiting for its chunks
  // has not arrived as far as the page is concerned: nothing the user does queues up behind it.
  // An action triggered on the client never waits, because the state only ever holds values whose
  // chunks the tab has.
  //
  // Realtime promises no order, so two pushed actions can run in the other order than the one
  // they were sent in, when the first of them waits for a chunk.
  //
  // The epoch is the page the action belongs to: a command reply's next action carries the page
  // the command was sent from, and a broadcast - one that came over SSE, or a command reply's self
  // echo - takes the page the registry answers for when it arrives. A navigation while the chunks
  // are fetched leaves the action stamped with that page, so that the queue drops it as stale. The
  // count of changes of the logged-in user is read on arrival too - for a command reply after the
  // reply's user has been taken up, so a sign-in's own action runs - and a change of user while the
  // chunks are fetched drops it the same way.
  //
  // The action goes on the queue marked as pushed: it was sent for the user the tab followed when
  // it arrived, so a mount that takes up another user doesn't keep it the way it keeps what the
  // page's own scripts dispatched (see #isOfCurrentUser), even when it arrived with the page's
  // epoch, in the window a popstate opens before the mount.
  // Deps: [:maps.get/2]
  static schedulePushedAction(
    action,
    chunkDigests,
    epoch = $.registryEpoch,
    actorKeyChanges = $.#actorKeyChanges(),
  ) {
    $.requestChunks(chunkDigests);

    if (ScriptRegistry.isLoaded(chunkDigests)) {
      $.scheduleAction(action, epoch, actorKeyChanges, true);
      return;
    }

    ScriptRegistry.whenLoaded(chunkDigests).then(
      () => $.scheduleAction(action, epoch, actorKeyChanges, true),
      (digest) => {
        console.warn(
          "Hologram: dropped a pushed action whose chunk failed to load:",
          Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
          digest,
        );
      },
    );
  }

  // How many times the logged-in user changed (see LocalDatabase.actorKeyChanges). An app with no data
  // layer has no logged-in user to follow, so the count never moves.
  static #actorKeyChanges() {
    return Hologram.dataLayer?.actorKeyChanges() ?? 0;
  }

  // Made public to make tests easier
  //
  // Marks failed the document's own scripts (see #initialScriptDigests) that fail: the ones that
  // can't be fetched, and the ones that ran without announcing themselves, as a script with a
  // syntax error does (see ScriptRegistry.markFailedUnlessAnnounced). The ones that failed before
  // this point are read from what the shell recorded (see Hologram.UI.Runtime), the rest as they
  // fail. A script's error and load events don't bubble, so they are caught in the capture phase,
  // and a load event never reaches the window. A script is told by its path, which the URL's path
  // ends with, so that a script of another tool whose file name ends with the same digest isn't
  // taken for it. By its end, since the app can be served under a path of its own. The server
  // writes a src with no query string or fragment, so a script whose src has one, like a copy
  // another tool loads with a version of its own, is another request, whose failure says nothing
  // about the document's own, even while that one still loads. A script of another tool can have a
  // src that isn't a URL, which the src property then gives as written, and which is none of the
  // document's own.
  static trackInitialScripts() {
    $.#recordInitialPageBundle();

    const initialScripts = $.#initialScripts();

    const withInitialDigest = (src, callback) => {
      let url;

      // URL.canParse would read better, but Safari has it only from version 17.
      try {
        url = new URL(src, document.baseURI);
      } catch {
        return;
      }

      // By the serialized URL, since a bare ? or # leaves search and hash empty.
      if (url.href.includes("?") || url.href.includes("#")) {
        return;
      }

      const script = initialScripts.find(({path}) =>
        url.pathname.endsWith(path),
      );

      if (script !== undefined) {
        callback(script.digest);
      }
    };

    // A script with the address of one that has its functions defined, like one another tool adds
    // with a query string of its own, says nothing about the code Hologram has. Marked failed, its
    // file would be fetched again on the next need, and left out of a copy of the page saved
    // meanwhile.
    const markFailed = (src) =>
      withInitialDigest(
        src,
        (digest) =>
          !ScriptRegistry.isLoaded([digest]) &&
          ScriptRegistry.markFailed(digest),
      );

    const markFailedUnlessAnnounced = (src) =>
      withInitialDigest(src, (digest) =>
        ScriptRegistry.markFailedUnlessAnnounced(digest),
      );

    // Told by name and namespace rather than with instanceof, which an element of another realm
    // fails. An SVG script has no src, and the document's own scripts are HTML ones. An error a
    // script raises targets the window, which has no name.
    const isScript = (event) =>
      event.target.localName === "script" &&
      event.target.namespaceURI === "http://www.w3.org/1999/xhtml";

    window.addEventListener(
      "error",
      (event) => isScript(event) && markFailed(event.target.src),
      true,
    );

    document.addEventListener(
      "load",
      (event) => isScript(event) && markFailedUnlessAnnounced(event.target.src),
      true,
    );

    // The shell's listeners give way to these, which see every event from here on, and what they
    // recorded is replayed once. Nothing is recorded twice or kept after.
    window.removeEventListener(
      "error",
      globalThis.Hologram._recordFailedScript,
      true,
    );

    document.removeEventListener(
      "load",
      globalThis.Hologram._recordLoadedScript,
      true,
    );

    (globalThis.Hologram._failedScripts ?? []).forEach(markFailed);
    (globalThis.Hologram._loadedScripts ?? []).forEach(
      markFailedUnlessAnnounced,
    );

    delete globalThis.Hologram._failedScripts;
    delete globalThis.Hologram._loadedScripts;
    delete globalThis.Hologram._recordFailedScript;
    delete globalThis.Hologram._recordLoadedScript;
  }

  // Takes over the popstates from the shell (see Hologram.UI.Runtime), once the runtime listens for
  // them, and returns the history entry the document was loaded for: its key where the browser has
  // the Navigation API (null elsewhere), its pathname, its state (its id, null when not known),
  // whether the browser left it before the runtime listened, and whether that move is handled as a
  // Back or Forward. Going between the entries the earlier page pushed fires popstate in a document
  // loaded from history too, which can happen before the runtime listens. The document starts as
  // the page of its own entry, and a move the browser made since is then handled like a popstate
  // that comes before the first render (see handlePopstateEvent). A recorded popstate is handled,
  // only the last one, since each takes over from the one before it. Where none was recorded, the
  // browser can still have moved before the shell ran, when scripts placed before it held the
  // parse, and the move is told apart from one a script made with the History API (see
  // #isMissedPress). A document with no shell (a test one) has no record.
  //
  // Made public to make tests easier
  static takeOverPopstates() {
    window.removeEventListener("popstate", globalThis.Hologram._recordPopstate);

    $.#isNotedReload = $.#takeReloadNote();

    const recordedPopstate = globalThis.Hologram._pendingPopstate ?? null;
    const shellEntry = globalThis.Hologram._documentEntry ?? null;

    delete globalThis.Hologram._documentEntry;
    delete globalThis.Hologram._pendingPopstate;
    delete globalThis.Hologram._recordPopstate;

    const documentEntry = $.#findDocumentEntry(shellEntry, recordedPopstate);

    if (!documentEntry.hasLeftEntry) {
      return {...documentEntry, isMoveHandled: false};
    }

    if (recordedPopstate !== null) {
      // A script can push or go to another entry after the press, before the runtime listens. The
      // press is then the script's to follow up, as with one it made itself, and handling it would
      // show the entry it went to under the address of the one the browser is on.
      if (!$.#isOnRecordedEntry(recordedPopstate)) {
        return {...documentEntry, isMoveHandled: false};
      }

      // App code can replace the entry's state after the press, before the runtime listens, and the
      // popstate is handled with the state the entry has now, as one that waits for the first render
      // reads it.
      Hologram.handlePopstateEvent({...recordedPopstate, state: history.state});
    } else if ($.#isMissedPress()) {
      // Without the Navigation API the press was found by address, and a page loaded for it with
      // nothing saved is reloaded with a note the next document skips the check for (see
      // #reloadEntry). Checked again, a script's push taken for a press would load the page over
      // and over.
      Hologram.handlePopstateEvent({
        isFoundByAddress: documentEntry.key === null,
        state: history.state,
      });
    } else {
      return {...documentEntry, isMoveHandled: false};
    }

    return {...documentEntry, isMoveHandled: true};
  }

  // Lists an entry the tab left untagged (see untaggedEntries).
  static #addUntaggedEntry(entryKey, untaggedEntry) {
    $.#refreshUntaggedEntries();
    $.untaggedEntries.set(entryKey, untaggedEntry);
    $.#writeUntaggedEntries();
  }

  // Takes in the tables a document stored, when they were stored for the identity this document
  // was rendered for. Tables stored for another identity can hold another user's data, and ones
  // stored with no tag - before stored tables were tagged, or after the identity changed under
  // them - can hold anyone's: the tables are left as they are then, which at boot is empty.
  static #adoptStoredEts(storedEts) {
    if (IdentityTracker.isCurrentTag(storedEts?.identityTag)) {
      ERTS.ets = storedEts.tables;
    }
  }

  // Takes the next number for a navigation the visitor began (see navigationCount).
  static #beginNavigation() {
    $.navigationCount += 1;

    return $.navigationCount;
  }

  // The mount data of the first page, from its boot data block. Its terms are read here rather than
  // at boot, when the mount asks for them, as a navigation's are read when its payload arrives.
  static #bootMountData() {
    const bootData = $.#bootData;

    return {
      actorEntityId: bootData.actorEntityId,
      actorKey: bootData.actorKey,
      componentRegistry: Deserializer.deserialize(bootData.componentRegistry),
      // A loaded document's state was rendered for the identity the document was loaded for.
      identityPeriod: IdentityTracker.documentPeriod,
      isServedState: true,
      pageDigest: bootData.pageDigest,
      pageModule: Deserializer.deserialize(bootData.pageModule),
      pageParams: Deserializer.deserialize(bootData.pageParams),
      requestedPage: $.#deserializeRequestedPage(bootData.requestedPage),
      selfEchoes: Deserializer.deserialize(bootData.selfEchoes),
      subReceiptAdds: Deserializer.deserialize(bootData.subReceiptAdds),
      subReceiptDrops: Deserializer.deserialize(bootData.subReceiptDrops),
      syncCountTypes: bootData.syncCountTypes,
      syncCounts: bootData.syncCounts,
      syncLazyKeys: bootData.syncLazyKeys,
      syncPoint: bootData.syncPoint,
      syncRebuildSeq: bootData.syncRebuildSeq,
      syncRows: bootData.syncRows,
      syncTokensDigest: bootData.syncTokensDigest,
    };
  }

  static #buildPagePath(toParam) {
    return Bitstring.toText(
      Elixir_Hologram_Router_Helpers["page_path/1"](toParam),
    );
  }

  static #buildPrefetchedPagesMapKey(eventTargetNode, pagePath) {
    return `${eventTargetNode.__hologramId__}:${pagePath}`;
  }

  // The digest of the bundle the document's asset manifest names under the given static path, or
  // null when it names none.
  static #bundleDigest(staticPath) {
    const path = globalThis.Hologram.assetManifest?.[staticPath];

    return path?.match(/-([^-]+)\.js$/)?.[1] ?? null;
  }

  // Mirrors Hologram.Router.Helpers.chunk_bundle_path/1
  static #chunkBundlePath(chunkDigest) {
    return `/hologram/chunk-${chunkDigest}.js`;
  }

  // The digest of the chunk files of the build the document was served from, sent in the boot data.
  static #chunksDigest() {
    return globalThis.Hologram.chunksDigest ?? null;
  }

  static #dataModelBundleDigest() {
    return $.#bundleDigest("hologram/data-model.js");
  }

  // The part of an entry's URL that names its page: the path and the query string, since the query
  // string's params are the page's params too, without the fragment, which is a place in the page.
  static #entryAddress(url) {
    const {pathname, search} = new URL(url);

    return pathname + search;
  }

  // The document's own entry, when the browser is still on it.
  static #currentDocumentEntry(key) {
    return {
      address: $.#entryAddress(window.location.href),
      hasLeftEntry: false,
      key: key,
      pathname: window.location.pathname,
      state: history.state,
    };
  }

  // Defines the functions of the scripts that announced themselves (see ScriptRegistry), and lets
  // the waiting mount through when they were the last ones it waited for.
  static #defineLoadedScripts() {
    let defineError = null;

    try {
      ScriptRegistry.defineLoaded(Hologram.#deps);
    } catch (error) {
      defineError = error;
    }

    if (defineError === null) {
      MountGate.settle();
      return;
    }

    // The scripts defined besides one whose definitions raised still let the mount through. The
    // definition's error is raised first, and one the mount raises after it, in a task of its own,
    // so that neither hides the other.
    try {
      MountGate.settle();
    } catch (settleError) {
      setTimeout(() => {
        throw settleError;
      });
    }

    throw defineError;
  }

  static #defineManuallyPortedFunctions() {
    Interpreter.defineManuallyPortedFunction(
      "Application",
      "get_env/3",
      "public",
      ManuallyPortedElixirApplication["get_env/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Cldr.Locale",
      "language_data/0",
      "public",
      ManuallyPortedElixirCldrLocale["language_data/0"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Cldr.Validity.U",
      "encode_key/2",
      "public",
      ManuallyPortedElixirCldrValidityU["encode_key/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Code",
      "ensure_compiled/1",
      "public",
      ManuallyPortedElixirCode["ensure_compiled/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Code",
      "ensure_loaded/1",
      "public",
      ManuallyPortedElixirCode["ensure_loaded/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Exception",
      "format_stacktrace/1",
      "public",
      ManuallyPortedElixirException["format_stacktrace/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "FunctionClauseError",
      "blame/2",
      "public",
      ManuallyPortedElixirFunctionClauseError["blame/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "FunctionClauseError",
      "message/1",
      "public",
      ManuallyPortedElixirFunctionClauseError["message/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "call/4",
      "public",
      ManuallyPortedElixirHologramJS["call/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "delete/3",
      "public",
      ManuallyPortedElixirHologramJS["delete/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "dispatch_event/5",
      "public",
      ManuallyPortedElixirHologramJS["dispatch_event/5"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "element/1",
      "public",
      ManuallyPortedElixirHologramJS["element/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "eval/1",
      "public",
      ManuallyPortedElixirHologramJS["eval/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "exec/1",
      "public",
      ManuallyPortedElixirHologramJS["exec/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "get/3",
      "public",
      ManuallyPortedElixirHologramJS["get/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "instanceof/3",
      "public",
      ManuallyPortedElixirHologramJS["instanceof/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "new/3",
      "public",
      ManuallyPortedElixirHologramJS["new/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "set/4",
      "public",
      ManuallyPortedElixirHologramJS["set/4"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.JS",
      "typeof/2",
      "public",
      ManuallyPortedElixirHologramJS["typeof/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Hologram.Router.Helpers",
      "asset_path/1",
      "public",
      ManuallyPortedElixirHologramRouterHelpers["asset_path/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "inspect/1",
      "public",
      ManuallyPortedElixirIO["inspect/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "inspect/2",
      "public",
      ManuallyPortedElixirIO["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "inspect/3",
      "public",
      ManuallyPortedElixirIO["inspect/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "warn/1",
      "public",
      ManuallyPortedElixirIO["warn/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "warn/2",
      "public",
      ManuallyPortedElixirIO["warn/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "IO",
      "warn_once/3",
      "public",
      ManuallyPortedElixirIO["warn_once/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Kernel",
      "inspect/1",
      "public",
      ManuallyPortedElixirKernel["inspect/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Kernel",
      "inspect/2",
      "public",
      ManuallyPortedElixirKernel["inspect/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "contains?/2",
      "public",
      ManuallyPortedElixirString["contains?/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "downcase/1",
      "public",
      ManuallyPortedElixirString["downcase/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "downcase/2",
      "public",
      ManuallyPortedElixirString["downcase/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "replace/3",
      "public",
      ManuallyPortedElixirString["replace/3"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "trim/1",
      "public",
      ManuallyPortedElixirString["trim/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "upcase/1",
      "public",
      ManuallyPortedElixirString["upcase/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String",
      "upcase/2",
      "public",
      ManuallyPortedElixirString["upcase/2"],
    );

    Interpreter.defineManuallyPortedFunction(
      "String.Tokenizer",
      "tokenize/1",
      "public",
      ManuallyPortedElixirStringTokenizer["tokenize/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "Task",
      "await/1",
      "public",
      ManuallyPortedElixirTask["await/1"],
    );

    Interpreter.defineManuallyPortedFunction(
      "URI",
      "encode/2",
      "public",
      ManuallyPortedElixirURI["encode/2"],
    );
  }

  // The requested page of an error page's payload or boot data, which carry none for any other
  // page.
  static #deserializeRequestedPage(requestedPage) {
    if (requestedPage === undefined) {
      return null;
    }

    return {
      pageModule: Deserializer.deserialize(requestedPage.pageModule),
      pageParams: Deserializer.deserialize(requestedPage.pageParams),
    };
  }

  // Everything the page being left armed is dropped at the boundary: a debounce or throttle
  // timer, every registry listener - a <window>/<document> binding, a click_outside, a reach or
  // resize observer - and the elements its refs named. A timer outlives the page that armed it,
  // and a listener attached to a target the patch does not own would observe the patch itself: a
  // detached element's observer reports it at 0x0, a shortened document fires the scroll the
  // browser clamps, and every such dispatch would carry the destination's epoch. A ref looked up
  // before the destination's first render would get an element of the page being left. Nothing of
  // the destination exists yet at either boundary, so nothing of it is taken, and the mount's
  // render attaches its listeners afresh. Cancel, not flush: a dispatch must never execute on a
  // page the user has left.
  static #disarmLeftPage() {
    Debouncer.cancelAll();
    Throttler.cancelAll();
    EventListenerRegistry.detachAll();
    ElementRefRegistry.clear();

    // A page left before it mounted never showed its exception.
    $.#serverError = null;

    // Nothing of the destination is on screen yet, whichever way it arrives.
    $.isPageShown = false;
  }

  // Takes the page's own bundle out of the document the server described, leaving every other
  // script it carries to be patched in and run.
  //
  // The bundle is fetched here rather than through the patch so that a failure to load is
  // noticed - ScriptRegistry gives it a failure path, which a script the patch creates would
  // not have. It also settles what a script element cannot express on its own: a script is keyed
  // by the source it loads, so navigating back to a page whose bundle is already in the document
  // would adopt that element and never run it, while navigating to a page whose bundle is in
  // memory but absent from the document would run it a second time.
  //
  // The document is the one just built from the tree, so it is edited in place.
  static #dropPageBundleScript(virtualDocument, pageModule, pageDigest) {
    const key = `__hologramScript__:${$.#pageBundlePath(pageModule, pageDigest)}`;

    const headVnode = virtualDocument.children.find(
      (childVnode) => childVnode?.sel === "head",
    );

    if (headVnode) {
      headVnode.children = headVnode.children.filter(
        (childVnode) => childVnode?.key !== key,
      );
    }
  }

  // Records a timing when a benchmark asked for them by putting an array at
  // globalThis.Hologram.timings before the page script ran. The time is unrounded, and "at" is
  // the time of the push since the navigation started.
  static #recordTiming(entry) {
    const timings = globalThis.Hologram.timings;

    if (Array.isArray(timings)) {
      timings.push({...entry, at: performance.now()});
    }
  }

  // The rest of an asynchronous action, once its promise resolved, still holding the lock.
  static #endAsyncAction(
    resolved,
    batch,
    startedComponentStruct,
    componentModule,
    name,
    target,
    startTime,
    epoch,
    actorKeyChanges,
  ) {
    // The await can span a navigation, and the result belongs to the page the action ran on. Its
    // target may resolve on the destination too - "page", "layout", a cid both pages use - to an
    // instance that never produced it, and when it does not resolve the registry write faults. So
    // the result is dropped whole: the struct, the next command, the render, the next page, as
    // the queue would drop the next action. The synchronous path needs no such check: the queue
    // compared the epoch just before running the action, and nothing can navigate inside a
    // synchronous call. Resolved rather than rejected, so that the queue's finally releases the
    // component and goes on.
    if ($.#hasPageBeenLeft(epoch)) {
      // The action's writes are not the page's: a batch outlives the page that made it, so it is
      // sealed as the action returned rather than dropped with the result.
      Hologram.dataLayer?.closeBatch(batch);

      // A batch of a user who logged out during the await was stamped when it opened, so the close
      // sets it aside, and the flush sends only the acting user's writes.
      Hologram.dataLayer?.flush();

      globalThis.Hologram.isProfilingEnabled = false;

      console.warn(
        "Hologram: dropped the result of an action whose page has been left:",
        Interpreter.inspect(name),
      );

      return;
    }

    Hologram.#processActionResult(
      resolved,
      batch,
      startedComponentStruct,
      componentModule,
      name,
      target,
      startTime,
      epoch,
      actorKeyChanges,
    );
  }

  // A document load leaves a shim that buffers whatever the page's script dispatches before the
  // runtime exists, since there is nothing yet to dispatch it to. The mount is the first moment
  // any of it can be answered, so that is where it enters the queue, stamped with the mount's
  // page. A dispatch made once the runtime is up needs no buffer - it carries the epoch of the
  // page that made it and waits on that instead.
  static #enqueuePendingJsInteropActions() {
    const actions = Hologram.pendingJsInteropActions;
    Hologram.pendingJsInteropActions = [];

    actions.forEach(([actionName, target, params]) => {
      const action = Type.actionStruct({
        name: Type.atom(actionName),
        params: JsInterop.boxActionParam(params),
        target: Type.bitstring(target),
      });

      ActionQueue.enqueue(action, $.registryEpoch, $.#actorKeyChanges());
    });
  }

  static #ensureDomNodeHasHologramId(eventNode) {
    if (typeof eventNode.__hologramId__ === "undefined") {
      eventNode.__hologramId__ = Utils.uuidv7();
    }
  }

  // Settles the start of the document as failed, unless it has settled already (see bootState).
  // Called by the start's steps when they raise, which are also run by later navigations, where
  // the start has settled.
  static #failBoot() {
    if ($.bootState === "pending") {
      $.#settleBoot("failed");
    }
  }

  // The history entry the document was loaded for (see takeOverPopstates). Where the browser has
  // the Navigation API, it names that entry, and entries are compared by key, which replaceState
  // keeps: the browser is still on the entry, or the shell recorded it, or its id isn't known,
  // since an entry's state can be read only while the browser is on it.
  //
  // Elsewhere the same order goes by address, against the one the document was loaded from, and a
  // fragment doesn't count. Only on a reloaded document or one loaded by Back or Forward, the loads
  // that come with entries the earlier page pushed. On any other load a change of address is one a
  // script made, and the shell's record is taken as the document's own entry.
  static #findDocumentEntry(shellEntry, recordedPopstate) {
    const activation = globalThis.navigation?.activation;

    if (activation) {
      const key = activation.entry.key;

      if (globalThis.navigation.currentEntry.key === key) {
        return $.#currentDocumentEntry(key);
      }

      // The browser has left the entry. Its address is read from the browser's list of the tab's
      // entries, which follows a script's replaceState, while the activation entry keeps the
      // address it was loaded under, and the shell's record holds the one when the shell ran.
      const isShellEntry = shellEntry?.key === key;

      const url =
        globalThis.navigation.entries().find((entry) => entry.key === key)
          ?.url ??
        (isShellEntry ? shellEntry.href : null) ??
        activation.entry.url;

      return {
        address: $.#entryAddress(url),
        hasLeftEntry: true,
        key: key,
        pathname: new URL(url).pathname,
        state: isShellEntry ? shellEntry.state : null,
      };
    }

    if (!$.#isLoadFromHistory()) {
      const entry = shellEntry ?? {
        href: window.location.href,
        pathname: window.location.pathname,
        state: history.state,
      };

      // A freshly loaded document has no entries of its own besides the one it was loaded for, so
      // a popstate to an entry with no state, at the document's address but for its #fragment, is
      // a jump within the page: a link to a #fragment, or Back after one. The page stays on screen
      // and takes the entry the browser is on as its own, as it would have once the runtime
      // listened.
      const isFragmentJump =
        recordedPopstate !== null &&
        recordedPopstate.state === null &&
        history.state === null &&
        shellEntry !== null &&
        $.#isSameDocumentAddress(window.location.href, shellEntry.href);

      return {
        address: $.#entryAddress(entry.href),
        hasLeftEntry: recordedPopstate !== null && !isFragmentJump,
        key: null,
        pathname: entry.pathname,
        state: entry.state,
      };
    }

    const loadUrl = $.#navigationTiming().name;

    // Two entries can share an address, as two visits of the same page do. A popstate the shell
    // recorded to an entry whose state isn't the document's own went to another one, even with the
    // same address, and is handled as a move from the entry the shell recorded.
    const isRecordedMoveToAnotherEntry =
      shellEntry !== null &&
      recordedPopstate !== null &&
      recordedPopstate.state !== shellEntry.state;

    if (
      $.#isSameDocumentAddress(window.location.href, loadUrl) &&
      !isRecordedMoveToAnotherEntry
    ) {
      return $.#currentDocumentEntry(null);
    }

    if (
      shellEntry !== null &&
      $.#isSameDocumentAddress(shellEntry.href, loadUrl)
    ) {
      return {
        address: $.#entryAddress(shellEntry.href),
        hasLeftEntry: true,
        key: null,
        pathname: shellEntry.pathname,
        state: shellEntry.state,
      };
    }

    return {
      address: $.#entryAddress(loadUrl),
      hasLeftEntry: true,
      key: null,
      pathname: new URL(loadUrl).pathname,
      state: null,
    };
  }

  // Drops the entry listed under the given key, if any (see untaggedEntries), and returns null, as
  // #findUntaggedEntry does for an entry it drops.
  static #dropUntaggedEntry(entryKey) {
    $.#removeUntaggedEntry(entryKey);

    return null;
  }

  // The listed entry the tab left untagged under the given key (see untaggedEntries), when its
  // address is still the given one, the address of the entry with that key (see #entryAddress). A
  // navigation that replaces the entry, as location.replace does, keeps its key for another page,
  // and so can a reload the server redirects to another query string, and an entry listed under
  // another address is then dropped.
  static #findUntaggedEntry(entryKey, address) {
    $.#refreshUntaggedEntries();

    const untaggedEntry = $.untaggedEntries.get(entryKey) ?? null;

    if (untaggedEntry === null || untaggedEntry.address === address) {
      return untaggedEntry;
    }

    $.#removeUntaggedEntry(entryKey);

    return null;
  }

  // Deps: [:maps.get/2]
  static #getActionName(action) {
    return Type.atomToString(Erlang_Maps["get/2"](Type.atom("name"), action));
  }

  static #getEventImplementation(eventType) {
    switch (eventType) {
      case "blur":
      case "focus":
        return FocusEvent;

      case "change":
        return ChangeEvent;

      case "click":
        return ClickEvent;

      case "click_outside":
        return ClickOutsideEvent;

      case "drag":
      case "dragend":
      case "dragenter":
      case "dragleave":
      case "dragover":
      case "dragstart":
        return DragEvent;

      case "drop":
        return DropEvent;

      case "input":
        return InputEvent;

      case "keydown":
      case "keyup":
        return KeyboardEvent;

      case "mousemove":
        return MouseEvent;

      case "pointercancel":
      case "pointerdown":
      case "pointermove":
      case "pointerup":
        return PointerEvent;

      case "reach_bottom":
      case "reach_left":
      case "reach_right":
      case "reach_top":
        return ReachEvent;

      case "resize":
        return ResizeEvent;

      case "scroll":
        return ScrollEvent;

      case "select":
        return SelectEvent;

      case "submit":
        return SubmitEvent;

      case "transitioncancel":
      case "transitionend":
      case "transitionrun":
      case "transitionstart":
        return TransitionEvent;
    }
  }

  // The snapshot saved for the given history entry under the given URL, or null when there is none.
  // An entry's id alone doesn't name its page: app code can push entries of its own with the id of
  // the page's. The URL stored in the snapshot is checked too, since the key holds only a hash of
  // it.
  static async #getPageSnapshot(historyId, url) {
    const pageSnapshot = await $.#readPageSnapshot(
      $.pageSnapshotKey(historyId, url),
    );

    return pageSnapshot?.url === url ? pageSnapshot : null;
  }

  // Deps: [:maps.get/2]
  static #getToParam(dispatch) {
    return Erlang_Maps["get/2"](
      Type.atom("to"),
      Erlang_Maps["get/2"](Type.atom("params"), dispatch),
    );
  }

  // Made public to make tests easier
  //
  // Saves the page to session storage, which is written synchronously: a write to OPFS is async
  // and may not finish before the document goes away. The next document moves the copy to OPFS
  // (see moveSessionSnapshots).
  static handleBeforeunloadEvent() {
    $.#savePageSnapshot(true);

    if ($.isEtsRestored) {
      $.saveEts();
    }
  }

  // Made public to make tests easier
  static handlePageshowEvent(event) {
    // A page the browser brings back from its back/forward cache.
    if (event.persisted) {
      // Before the check and the stream's handshake go out: a login whose tag was posted with its
      // cookie in before the channel opened has that cookie in their requests, and a post that comes
      // later is heard.
      IdentityBroadcast.resume();

      Hologram.checkIdentity();
      Sse.resume();
    }

    // Reconnect when page is restored from bfcache OR when navigating back from external page
    if (event.persisted || !Client.isConnected()) {
      Client.connect(true);
    }
  }

  // Made public to make tests easier
  static async handlePopstateEvent(event) {
    const wasPageAtLocation = $.isPageAtLocation;

    // Before anything else: the browser is on the entry already, and the page on screen is the one
    // being left until this decides otherwise.
    $.isPageAtLocation = false;
    $.isPopstateComing = false;

    // Read before anything is awaited: the browser can be on another entry by then.
    const entryKey = globalThis.navigation?.currentEntry?.key ?? null;
    const entryHref = window.location.href;
    const entryState = history.state;
    const untaggedEntry = $.#findUntaggedEntry(
      entryKey,
      $.#entryAddress(entryHref),
    );

    // Back or Forward before the first render waits for it: the first render matches the page's
    // own render against the page the server sent, and a page mounted before it would be matched
    // instead. The popstate then carries on as one on a running page. When the start failed the
    // page may never render, so the browser loads the entry it is on afresh, which is a normal
    // load and can't come back here (see #reloadEntry).
    const bootState =
      $.bootState === "pending"
        ? await new Promise((resolve) => $.bootStateWaiters.push(resolve))
        : $.bootState;

    if (bootState === "failed") {
      $.#reloadEntry(event.isFoundByAddress);

      return;
    }

    // App code can push an entry while the popstate waits, or the browser can move on to another
    // one. The entry this popstate went to is then no longer the one on screen, so its copy isn't
    // restored under another entry's address. Told by key where the browser gives one, since app
    // code can replace the entry, keeping its key, and that is handled below. Without keys, by the
    // address.
    if (
      entryKey !== null
        ? globalThis.navigation.currentEntry.key !== entryKey
        : window.location.href !== entryHref
    ) {
      return;
    }

    // The URL of the entry the browser went to, which app code can have replaced while the popstate
    // waited. Read before anything else is awaited, after which the address bar can show another one.
    const entryUrl = $.#entryUrl();

    // The browser has gone back or forward, which takes over from a page still on its way, waiting
    // for its frame or a redirect's hop. Counted before the early returns below too: a Back between
    // #fragments of the page on screen is still what the visitor did last.
    const navigation = $.#beginNavigation();

    // The id of the entry the browser went to. An entry a document left untagged (see
    // untaggedEntries) is tagged with the id its page was given, as one more of the page's entries,
    // and the copy under that id is restored as usual. Never with the history id, which is that of
    // whichever page is on screen then. Only while the browser is still on the entry, else the
    // entry stays listed for the next return.
    //
    // The entry was looked up before the wait for the first render, and app code can replace it in
    // the meantime, keeping its key for another page or giving it a state of its own. The entry is
    // then dropped as findUntaggedEntry drops it, and its id is read from the entry as it is now,
    // not from the event. The same goes for any entry whose address or state app code replaced
    // during the wait.
    let historyEntryId = event.state;

    if (
      untaggedEntry !== null &&
      globalThis.navigation.currentEntry.key === entryKey
    ) {
      if (
        $.#entryAddress(window.location.href) === untaggedEntry.address &&
        history.state === entryState
      ) {
        historyEntryId = untaggedEntry.pageId;
        history.replaceState(historyEntryId, null);
      } else {
        historyEntryId = history.state;
      }

      $.#removeUntaggedEntry(entryKey);
    } else if (
      window.location.href !== entryHref ||
      history.state !== entryState
    ) {
      historyEntryId = history.state;
    }

    // The browser fires popstate for a jump to a #fragment too, with the entry it made for it and
    // gave no id. Such an entry shows the page on screen, so it takes that page's id, and Back or
    // Forward between it and its page's other entries then names the page on screen as well. The
    // page stays as it is, and the browser scrolls. Not while a navigation is under way: the
    // page on screen is then giving way to another, whose id the history id does not hold yet.
    //
    // App code can push entries with no state too, for a query string of its own (a tab, a filter)
    // and with handling of its own, so an entry with no state under the page's path is left to it
    // the same way, and the page keeps its params. Hologram reads the query params a page declares,
    // so app code that pushes such entries should use names the page doesn't declare. One under
    // another path is another page's, and takes the path below, where it is reloaded, since
    // nothing was saved for it. So does one made while the page on screen had not followed the
    // browser to another page's entry, a navigation having taken over from that popstate: the entry
    // is under that other page's URL, even where the two share a path.
    //
    // A page with no id (see initHistoryId) has none to give, and the entry stays as it is.
    if (!$.#isNavigationUnderWay()) {
      if (
        historyEntryId === null &&
        wasPageAtLocation &&
        window.location.pathname === $.pagePath
      ) {
        if ($.historyId !== null) {
          history.replaceState($.historyId, null);
        }

        $.#markPageAtLocation();
        return;
      }

      if ($.historyId !== null && historyEntryId === $.historyId) {
        $.#markPageAtLocation();
        return;
      }
    }

    // The entry's page is loaded afresh, as any page is in a tab the server stopped (see
    // #loadAfresh). The browser shows the entry's URL already.
    if ($.#isStopped()) {
      return $.#loadAfresh(navigation, null);
    }

    // The same boundary as #showNewPage, on the history's side of it. It cannot wait for the
    // restore below, which a popstate carrying no snapshot skips.
    $.#disarmLeftPage();

    // What was awaiting belongs to the page being left, and the destination may hold the same
    // cids. Emptied here for the same reason the timers are cancelled here.
    $.#awaitingTargets.clear();

    let isSnapshotUnusable, pageSnapshot;

    $.#popstatesDeciding += 1;

    const popstate = ++$.#popstateCount;

    const isOvertaken = () =>
      popstate !== $.#popstateCount || navigation !== $.navigationCount;

    try {
      await $.#savePageSnapshot();

      // An entry with no id is not one Hologram saved a page under.
      pageSnapshot =
        historyEntryId === null
          ? null
          : await $.#getPageSnapshot(historyEntryId, entryUrl);

      // A snapshot is not restored when it was taken for another identity, where it can hold
      // another user's state, or with code other than the page's current one. Asked before
      // anything of the page being left is given up, and the identity first, since it needs no
      // round trip: where live reload runs, the code is a round trip to the server.
      isSnapshotUnusable =
        pageSnapshot !== null &&
        (!$.#isSnapshotOfCurrentIdentity(pageSnapshot) ||
          (await $.#isSnapshotOutdated(pageSnapshot)));

      // The reads above can finish in any order, and the browser is on a later popstate's entry. Or
      // a navigation started while they ran, a Link clicked on the page still on screen, say, and
      // that is what the visitor did last.
      if (isOvertaken()) {
        return;
      }

      // What the registry answers for is about to change either way: a restore swaps it for the
      // snapshot's, a snapshot that cannot be restored gives way to the page the server renders,
      // and with no snapshot the document is loaded afresh. So the epoch advances here -
      // otherwise an action armed before this point would settle against state that has been
      // replaced underneath it.
      $.registryEpoch = Math.max($.domEpoch, $.registryEpoch) + 1;
      $.#noteMountEpochStart($.registryEpoch);
    } finally {
      $.#popstatesDeciding -= 1;
    }

    // The server can have stopped serving the tab while the snapshot was read (see the check
    // above).
    if ($.#isStopped()) {
      return $.#loadAfresh(navigation, null);
    }

    // The epoch of the navigation this popstate opened. What follows waits, for the snapshot's
    // chunks and for the server, and a later navigation may supersede this one before either
    // answers - neither the answer nor the failure of a superseded wait says anything about the
    // navigation now in flight. That includes a Link clicked meanwhile, which moves no epoch
    // until its page arrives.
    const epoch = $.registryEpoch;
    const isSuperseded = () =>
      Math.max($.domEpoch, $.registryEpoch) !== epoch || isOvertaken();

    // A snapshot that cannot be restored gives way to the entry's page, asked for the way a fresh
    // visit asks for it: its middleware runs, so a page that requires a login redirects.
    if (isSnapshotUnusable) {
      // App code can have changed the entry's URL since the snapshot was found, and the page asked
      // for would be the one of the old URL.
      if ($.#entryUrl() !== entryUrl) {
        return $.#loadAfresh(navigation, null);
      }

      return $.#loadHistoryEntryPage(
        historyEntryId,
        pageSnapshot,
        epoch,
        navigation,
      );
    }

    // Every entry the tab has left with a known id has a snapshot, saved as it was left, in memory
    // or, for an entry a document before a reload left, in storage. So one with none is an entry
    // whose snapshot could not be read back, one that was left with no id known, or one that app
    // code made or put under another URL, for which the page was not saved. Nothing else describes
    // its page, and the state the document was loaded with belongs to whichever page and user the
    // tab started out with, so the browser loads the entry afresh (see #reloadEntry).
    if (pageSnapshot === null) {
      $.#reloadEntry(event.isFoundByAddress);

      return;
    }

    const pageModule = pageSnapshot.pageModule;

    // A mount still waiting belongs to a navigation this one supersedes, and nothing is put in its
    // place until the snapshot's chunks are in.
    MountGate.cancel();
    MountGate.require([]);

    // Closes the transition. A snapshot is restored only once its chunks are in, so that one that
    // cannot be restored leaves the tab as it was, and the entry's page is asked for instead. The
    // chunks are asked for only once the snapshot has passed every check of its code: an old
    // snapshot's chunks can still come from the HTTP cache, and loaded they would define old struct
    // code over the current one.
    const mount = async (
      isPageModuleRegistered,
      pageBundleDigests,
      snapshotChunksLoaded,
    ) => {
      const loaded = await snapshotChunksLoaded;

      // A later navigation took over meanwhile, or the page's bundle failed to load, which ended
      // this navigation already.
      if (isSuperseded() || ScriptRegistry.hasFailed(pageBundleDigests)) {
        return;
      }

      // So can whether the server serves the tab (see the check before the snapshot was read).
      if ($.#isStopped()) {
        return $.#loadAfresh(navigation, null);
      }

      // App code can have changed the entry's URL meanwhile. The snapshot is of the page under the
      // URL the entry had, and shown now it would stand under another, so the entry is reloaded. An
      // app whose own popstate listener rewrites the URL on every Back gets a fresh page each time.
      if ($.#entryUrl() !== entryUrl) {
        return $.#loadAfresh(navigation, null);
      }

      // The identity can have changed while the chunks loaded: a command's reply that was in
      // flight.
      if (!loaded || !$.#isSnapshotOfCurrentIdentity(pageSnapshot)) {
        return $.#loadHistoryEntryPage(
          historyEntryId,
          pageSnapshot,
          epoch,
          navigation,
        );
      }

      // The history id stays the page being left's until the registry holds the page of the entry
      // the browser went to: a snapshot saved meanwhile is of the page still on screen, and
      // belongs under that page's entry.
      $.historyId = historyEntryId;
      $.pagePath = window.location.pathname;
      $.#markPageAtLocation();

      // The snapshot was just found to be of the identity that lasts now, so the page belongs to
      // the period that lasts now, whichever document took it.
      $.#restorePageSnapshot(pageSnapshot, IdentityTracker.period);

      // What the document's scripts dispatched before its first mount was for its own page.
      // Emptied in the shim's array too, which the init may have yet to take over.
      $.pendingJsInteropActions = [];
      globalThis.Hologram._pendingJsInteropActions?.splice(0);

      // A document that hasn't mounted yet learns who it is for from its boot data. The check above
      // means its first period still lasts: no snapshot passes it once that period has ended,
      // before this document has saved one of its own. Before the answers and the counts, which the
      // ingest would otherwise let go of.
      if ($.#isFirstMountPending()) {
        $.#ingestBootData();
      }

      $.#restoreAnswers(pageSnapshot);
      Hologram.dataLayer?.restoreCounts(pageSnapshot.carriedCounts);

      $.#mountWhenReady(isPageModuleRegistered);
    };

    // Whether or not the tab holds the page's code, a live reload of it before the mount reloads
    // the tab (see LiveReload.handleReload()).
    $.#loadingPageModule = pageModule;

    if ($.#isPageModuleRegistered(pageModule)) {
      MountGate.require([]);

      return mount(true, [], $.#loadSnapshotChunks(pageSnapshot));
    }

    // Whether the failure callback ran through: the request's promise reports the same failure.
    let hasFailed = false;

    try {
      await Client.fetchPageDigest(
        pageModule,
        (pageDigest) => {
          // The scripts required and the mount waiting are the later navigation's by now.
          if (isSuperseded()) {
            return null;
          }

          // The snapshot was taken with another bundle of the page than the one the server serves
          // it under now (see #isSnapshotOutdated), so it gives way to the entry's page, the way a
          // snapshot that cannot be restored does in mount. The bundle is not asked for: the page
          // the server renders brings its own.
          if (pageDigest !== (pageSnapshot.pageDigest ?? null)) {
            if ($.#isStopped() || $.#entryUrl() !== entryUrl) {
              return $.#loadAfresh(navigation, null);
            }

            return $.#loadHistoryEntryPage(
              historyEntryId,
              pageSnapshot,
              epoch,
              navigation,
            );
          }

          // Asked for before the bundle, so that both load together.
          const snapshotChunksLoaded = $.#loadSnapshotChunks(pageSnapshot);

          LiveReload.recordPageBundle(pageModule, pageDigest);

          MountGate.require([pageDigest]);
          $.#requestPageBundle(pageModule, pageDigest);

          return mount(false, [pageDigest], snapshotChunksLoaded);
        },
        // The server didn't name the page's bundle: the socket is down, the answer timed out, or
        // the lookup failed, the page being one a deploy removed or renamed, which closes the
        // socket. Nothing says the snapshot can be restored, so the entry is loaded afresh, the way
        // a snapshot that cannot be read back is.
        () => {
          // When superseded, the scripts required and the mount waiting are the later navigation's.
          if (!isSuperseded()) {
            // The mount that would have closed this transition is never going to run.
            $.deadEpochs.add(epoch);
            $.#loadAfresh(navigation, null);
          }

          // Last, so that a throw from this callback itself still surfaces: with the socket down,
          // the request calls it inside its promise's executor, which turns the throw into the
          // promise's failure.
          hasFailed = true;
        },
      );
    } catch (error) {
      if (!hasFailed) {
        throw error;
      }
    }
  }

  // Hands a page to the browser: as a new history entry, or in place of the entry the tab is on
  // when the page was being loaded into that one.
  //
  // To a URL only a fragment apart from the address bar's, an assign or a replace would jump within
  // the document and leave this page up. So the URL goes on the entry first and the document is
  // reloaded. An entry's own URL is reloaded the same way.
  static #handToBrowser(url, isInEntry) {
    const isAddressBarUrl = $.#isAddressBarUrl(url);

    if (isInEntry && isAddressBarUrl) {
      history.replaceState(history.state, null, url);
      Hologram.reloadBrowserLocation();
    } else if (isAddressBarUrl && $.#hasFragment(url)) {
      history.pushState(null, null, url);
      Hologram.reloadBrowserLocation();
    } else if (isInEntry) {
      Hologram.replaceBrowserLocation(url);
    } else {
      Hologram.navigateBrowserTo(url);
    }
  }

  // An empty fragment counts: the browser treats a URL ending in # as a jump too.
  static #hasFragment(url) {
    return new URL(url, window.location.href).href.includes("#");
  }

  // A 53-bit hash of the given string (cyrb53) in base 36.
  static #hash(string) {
    let h1 = 0xdeadbeef;
    let h2 = 0x41c6ce57;

    for (let i = 0; i < string.length; ++i) {
      const code = string.charCodeAt(i);
      h1 = Math.imul(h1 ^ code, 2654435761);
      h2 = Math.imul(h2 ^ code, 1597334677);
    }

    h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507);
    h1 ^= Math.imul(h2 ^ (h2 >>> 13), 3266489909);
    h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507);
    h2 ^= Math.imul(h1 ^ (h1 >>> 13), 3266489909);

    const hash = 4294967296 * (2097151 & h2) + (h1 >>> 0);

    return hash.toString(36);
  }

  // Made public to make tests easier
  //
  // A page bundle or a chunk failed, one the document carried from the start or one requested
  // since (see ScriptRegistry.failureHandler). When the mount waits for it, the mount is never
  // going to run, so the epoch is recorded dead: what belongs to it is dropped rather than held
  // (see #runActions). A script no longer required belongs to a navigation a later one superseded,
  // and its failure says nothing about the one now in flight.
  //
  // Answers whether the failure is one the tab is prepared for, which is what keeps it from being
  // raised: a chunk that only a snapshot restore waits for, which goes on without the snapshot when
  // it cannot have it.
  static handleScriptFailure(digest) {
    if (MountGate.requires(digest)) {
      MountGate.cancel();
      $.deadEpochs.add(Math.max($.domEpoch, $.registryEpoch));

      return false;
    }

    return Array.from($.#restoresInFlight).some((digests) =>
      digests.includes(digest),
    );
  }

  // Whether the page the given epoch names is gone (see #hasPageBeenLeft).
  static isPageLeft(epoch) {
    return $.#hasPageBeenLeft(epoch);
  }

  // Whether the page an epoch names is gone: left for another page, or never mounted because its
  // navigation failed. The one definition behind every drop - the queue's, a command's, an
  // asynchronous action's result - so that they cannot disagree about it. Equality means the page
  // has not been left: a navigation away from it always moves one side past it, and a mount only
  // brings the two level.
  static #hasPageBeenLeft(epoch) {
    return (
      epoch < Math.max($.domEpoch, $.registryEpoch) || $.deadEpochs.has(epoch)
    );
  }

  // Made public to make tests easier
  //
  // Gives the document's page its history id, from the entry the document was loaded for (see
  // takeOverPopstates).
  static initHistoryId(documentEntry) {
    const untaggedEntry = $.#isLoadOfExistingEntry()
      ? $.#findUntaggedEntry(documentEntry.key, documentEntry.address)
      : $.#dropUntaggedEntry(documentEntry.key);

    if (untaggedEntry !== null) {
      // The entry an earlier document left untagged (see untaggedEntries). The page takes the id
      // that document's page was given, so a load by Back or Forward restores that page's copy, and
      // a reload saves under the same id. Before the entry's own id: an entry is listed only after
      // the tab was last on it, so an id it still carries is older, and the copy saved under that
      // id stays behind (#1065 tracks removing saved copies). The entry is tagged with the listed
      // id, unless the browser left it again before the runtime listened, when it stays listed.
      $.historyId = untaggedEntry.pageId;

      if (!documentEntry.hasLeftEntry) {
        history.replaceState($.historyId, null);
        $.#removeUntaggedEntry(documentEntry.key);
      }
    } else if (documentEntry.state) {
      // The entry carries an id when the tab has been on it before: gone back or forward to,
      // reloaded, or, in Chrome, loaded again under the same URL.
      $.historyId = documentEntry.state;
    } else if (!documentEntry.hasLeftEntry) {
      $.historyId = $.#newHistoryId();

      // Only tags the entry with its id. Given no URL, the browser keeps the one the user opened,
      // query string and fragment included.
      history.replaceState($.historyId, null);
    } else if (documentEntry.key !== null) {
      // The browser left the document's entry before the runtime listened, and the entry's id
      // isn't known: the entry had none, or it was left before the shell recorded it (see
      // takeOverPopstates). The page gets a new id, and the entry is listed with it, to be tagged
      // once the browser returns to it (see untaggedEntries).
      $.historyId = $.#newHistoryId();

      $.#addUntaggedEntry(documentEntry.key, {
        address: documentEntry.address,
        pageId: $.historyId,
      });
    } else {
      // The same, where the browser has no key for the entry: the page has no entry to be saved
      // under.
      $.historyId = null;
    }

    // A move no Back or Forward was taken for (see takeOverPopstates) is a script's push or a jump
    // to a #fragment, and leaves the page on screen on the entry the browser went to. An entry with
    // no state is tagged with the page's id, as one more of its entries, so Back or Forward to it
    // restores the page. An entry a script pushed with state of its own is left alone.
    if (
      documentEntry.hasLeftEntry &&
      !documentEntry.isMoveHandled &&
      $.historyId !== null &&
      history.state === null
    ) {
      history.replaceState($.historyId, null);
    }
  }

  // Executed only once, on the initial page load.
  // Deps: [:maps.get/2]
  static async #init() {
    // First, since everything below can read the data model: the handlers registered here as much
    // as the boot itself.
    await $.defineDataModel();

    // Next, since the ETS tables restored below can hold stored functions, which compile through a
    // script element that needs the nonce.
    App.loadCspNonce();

    // Then, since the snapshot check below reads the page digest and the asset manifest from it.
    $.readBootData();

    window.addEventListener("error", (event) => {
      $.handleUncaughtError(event.error);
    });

    // Async action errors surface as rejected Promises (from the .then() path
    // in executeAction) and fire "unhandledrejection" instead of "error".
    window.addEventListener("unhandledrejection", (event) => {
      $.handleUncaughtError(event.reason);
    });

    window.addEventListener("beforeunload", Hologram.handleBeforeunloadEvent);

    // Before any popstate is handled, which looks the entry up in the list.
    $.loadUntaggedEntries();

    window.addEventListener("popstate", Hologram.handlePopstateEvent);

    // The page on screen is the document's own, which a popstate taken over below leaves.
    $.isPageAtLocation = true;

    // Right after the listener above, so that no popstate falls between the shell's records and
    // the listener.
    const documentEntry = $.takeOverPopstates();

    // The page's URL is the address of the document's entry, or of the entry the browser went to
    // when the move is left to the page (see takeOverPopstates).
    $.pageUrl = documentEntry.isMoveHandled
      ? documentEntry.address
      : $.#entryUrl();

    $.listenForEntryChange();

    // The page is being left, for good or into the browser's back/forward cache, where other
    // documents of the tab can change the list of entries it left untagged.
    window.addEventListener("pagehide", () => {
      Sse.suspend();
      IdentityBroadcast.suspend();
      $.untaggedEntriesMayBeStale = true;
    });

    window.addEventListener("pageshow", Hologram.handlePageshowEvent);

    // Losing focus definitively ends any burst of events from an element, so its pending
    // debounced dispatches fire now instead of waiting out the rest of their windows.
    document.addEventListener("focusout", (event) =>
      Debouncer.flush(event.target),
    );

    // Submit is a commit point: everything entered into the form is logically before it, so the
    // form's pending debounced dispatches run first. Capture phase guarantees the flush precedes
    // the form's own bound handler reading the event payload and dispatching.
    document.addEventListener(
      "submit",
      (event) => Debouncer.flushWithin(event.target),
      true,
    );

    $.initIdentity();

    // Recorded before anything is awaited: a jump to a #fragment can come at any point from here
    // on. Neither branch below changes the URL, and a snapshot restored at boot is of the page the
    // document was loaded for, under that URL.
    $.pagePath = documentEntry.pathname;

    $.initHistoryId(documentEntry);

    // The entry's snapshot is restored only for Back and Forward (see
    // isDocumentSnapshotRestorable), which includes the reload a document makes for a Back or
    // Forward it can't show itself (see #reloadEntry).
    const isFromHistory =
      $.wasReloadedForHistoryEntry() || $.isBackForwardLoad();

    if ($.historyId !== null && isFromHistory) {
      const pageSnapshot = await $.#getPageSnapshot(
        $.historyId,
        documentEntry.address,
      );

      if ($.isDocumentSnapshotRestorable(pageSnapshot, isFromHistory)) {
        $.#documentSnapshot = pageSnapshot;
      }
    }

    await $.restoreEts();

    // The data layer's replica identity, durable store and tab group, before the mount: the restore
    // that follows the mount runs synchronously, and the group is joined before the stream opens.
    // The actor is read only when the group is named by it - the mount finds it already read, as it
    // has always taken what is held over what the page defines.
    await Hologram.dataLayer?.boot({
      readActorKey: () => ($.#mountData ??= $.#bootMountData()).actorKey,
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
    if (Hologram.dataLayer) {
      IdentityBroadcast.start();
    }

    App.maybeLoadInstanceId();
    Client.connect(false);

    Hologram.#defineManuallyPortedFunctions();
    Hologram.dataLayer?.defineManuallyPortedFunctions();

    // virtualDocument stays null here: the first render() mirrors itself onto the server's DOM,
    // which is what makes those nodes survive the first patch. Reading the page into a vdom of
    // its own instead would describe it in terms the render never uses - the keys it carries are
    // the render's, not the markup's - and every node would fail to match and be rebuilt.

    console.inspect = (term) => console.log(Interpreter.inspect(term));

    $.pendingJsInteropActions = globalThis.Hologram._pendingJsInteropActions;
    globalThis.Hologram.dispatchAction = $.dispatchAction;

    delete globalThis.Hologram._pendingJsInteropActions;

    // A page bundle or a chunk announces itself when it has run (see ScriptRegistry), which can be
    // before or after this point: the ones that ran already are defined here, the rest as they
    // announce themselves.
    document.addEventListener("hologram:scriptLoaded", () =>
      Hologram.#defineLoadedScripts(),
    );

    // The document's own page bundle and chunks are what its mount waits for. Their script
    // elements are in the document the server sent, so they are not requested. The mount's wait
    // and the failure handler are set before the scripts are tracked, which can find some of them
    // failed already.
    MountGate.require($.#initialScriptDigests());
    ScriptRegistry.failureHandler = (digest) => $.handleScriptFailure(digest);

    ScriptRegistry.markRequested($.#initialScripts());
    $.trackInitialScripts();

    (globalThis.Hologram.initialChunkDigests ?? []).forEach((digest) =>
      $.#chunkDigests.add(digest),
    );

    Hologram.#defineLoadedScripts();

    Hologram.#isInitiated = true;
  }

  static #entryUrl() {
    return `${window.location.pathname}${window.location.search}`;
  }

  // What names the entry a document reloads into: its id and the URL it is under.
  static #historyReloadMarker() {
    return `${history.state} ${$.#entryUrl()}`;
  }

  // The digests of the scripts the document the server sent carries script elements for, besides
  // the runtime: its page bundle and the chunks its page needs. A document that names none (a test
  // one) has none.
  static #initialScriptDigests() {
    const pageDigest = globalThis.Hologram.initialPageDigest;
    const chunkDigests = globalThis.Hologram.initialChunkDigests ?? [];

    return pageDigest === undefined
      ? chunkDigests
      : [pageDigest, ...chunkDigests];
  }

  // Whether what's waiting to mount was made for an identity the tab has moved on from while its
  // code loaded. A page's state and rows aren't the current user's, and mounting it would take the
  // tab back to that user. A page of the same user in a new session has nothing to lose. A
  // restored snapshot says nothing about which user it holds, so it's enough that its period ended.
  static #isMountOfPreviousUser() {
    if (!$.#shouldLoadMountData) {
      return (
        $.pageIdentityPeriod !== null &&
        !IdentityTracker.isCurrent($.pageIdentityPeriod)
      );
    }

    const period = $.#mountData?.identityPeriod;

    return (
      period !== null &&
      period !== undefined &&
      !IdentityTracker.isCurrent(period) &&
      Hologram.dataLayer?.holdsOtherUser($.#mountData.actorKey) === true
    );
  }

  // Whether an action stamped with the given epoch and count of changes of the logged-in user was
  // dispatched for the user the tab follows now. It was when no user change happened since, and when
  // the only changes since are the tab taking up the user of the page it was dispatched for, during
  // that page's transition (see #mountedUserChange) - however many times the count moved on the
  // way, since all the page's scripts dispatched then was for the page's user. A pushed action was
  // sent for the user the tab followed when it arrived, not for the page, so it counts only when no
  // user change happened since.
  static #isOfCurrentUser(epoch, actorKeyChanges, isPushed = false) {
    const current = $.#actorKeyChanges();

    if (actorKeyChanges === current) {
      return true;
    }

    const change = $.#mountedUserChange;

    // A stamp never exceeds the current count, so one from the change's start on is within it.
    return (
      !isPushed &&
      change !== null &&
      change.epoch === epoch &&
      actorKeyChanges >= change.before &&
      change.after === current
    );
  }

  // Whether a payload was described for an identity that has since changed: a prefetch kept across
  // a logout, or a response that left the server before one. A payload stamped with no period
  // predates stamping.
  static #isOfEndedIdentity(payload) {
    return (
      payload.identityPeriod !== null &&
      payload.identityPeriod !== undefined &&
      !IdentityTracker.isCurrent(payload.identityPeriod)
    );
  }

  // The document's own page bundle runs whether or not its first mount does, so a live reload must
  // know of it before then (see LiveReload.handleReload()).
  static #recordInitialPageBundle() {
    const pageDigest = globalThis.Hologram.initialPageDigest;

    if (pageDigest !== undefined) {
      LiveReload.recordPageBundleRequest(
        Deserializer.deserialize($.#bootData.pageModule),
        pageDigest,
      );
    }
  }

  // The scripts #initialScriptDigests names, each as {digest, path}, the path built the way a
  // navigation builds the one it requests.
  static #initialScripts() {
    const pageDigest = globalThis.Hologram.initialPageDigest;

    const chunkScripts = (globalThis.Hologram.initialChunkDigests ?? []).map(
      (digest) => ({digest: digest, path: $.#chunkBundlePath(digest)}),
    );

    if (pageDigest === undefined) {
      return chunkScripts;
    }

    const pageModule = Deserializer.deserialize($.#bootData.pageModule);

    return [
      {digest: pageDigest, path: $.#pageBundlePath(pageModule, pageDigest)},
      ...chunkScripts,
    ];
  }

  // Whether a history entry's state is an id Hologram made (see #newHistoryId).
  static #isHologramHistoryId(state) {
    return typeof state === "string" && state.startsWith($.#HISTORY_ID_PREFIX);
  }

  // Whether the document was reloaded or loaded by Back or Forward, the loads that come with
  // entries the earlier page pushed. A browser that keeps no record of it answers no, and so does
  // the reload an earlier document made for a press found by address (see #reloadEntry): the press
  // was handled, and a change of address since is one a script made.
  // Whether the document was loaded for an entry the tab already had, by a reload or by Back or
  // Forward, rather than by a navigation, which makes a new entry or replaces one. A replacement,
  // as location.replace makes, keeps the entry's key, and even its path when only the query string
  // changes, but its document is another page, so it takes no id listed for the entry (see
  // untaggedEntries). Where the browser keeps no record of how the document was loaded, it is
  // taken for a navigation.
  static #isLoadOfExistingEntry() {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const type = $.#navigationTiming()?.type;

    return type === "reload" || type === "back_forward";
  }

  static #isLoadFromHistory() {
    if ($.#isNotedReload) {
      return false;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const type = $.#navigationTiming()?.type;

    return type === "reload" || type === "back_forward";
  }

  // Whether the browser's move off the document's own entry, one no popstate was recorded for, was
  // a Back or Forward press rather than an entry a script pushed, which is left to the script (see
  // takeOverPopstates). Only on the loads that come with entries the earlier page pushed. Where the
  // browser has the Navigation API, an entry before the document's own is a Back press, and one
  // after it that isn't the last a Forward press, since a push drops the entries after the one it
  // is made from. The last entry is a Forward press only when its state is an id Hologram made.
  // Elsewhere the address has changed (see #findDocumentEntry), which is all that is known.
  static #isMissedPress() {
    if (!$.#isLoadFromHistory()) {
      return false;
    }

    const navigation = globalThis.navigation;

    if (!navigation?.activation) {
      return true;
    }

    const currentIndex = navigation.currentEntry.index;

    if (currentIndex < navigation.activation.entry.index) {
      return true;
    }

    if (currentIndex < navigation.entries().length - 1) {
      return true;
    }

    return $.#isHologramHistoryId(history.state);
  }

  // Whether a navigation has begun whose page is not mounted yet: a popstate is deciding what to
  // show, or the page it shows is on screen ahead of the registry, or the registry answers for it
  // ahead of the screen, or it is mounting.
  static #isNavigationUnderWay() {
    return (
      $.#popstatesDeciding > 0 || $.domEpoch !== $.registryEpoch || $.isMounting
    );
  }

  // Whether the element can be the one the server wrote, as the CSP specification decides whether an
  // element is nonceable: an attribute holding "<script" or "<style" is the trace of an injected
  // unclosed tag that has absorbed the real element's attributes, its nonce among them.
  static #isNonceable(element) {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return Array.from(element.attributes).every(({name, value}) => {
      const text = `${name} ${value}`.toLowerCase();
      return !text.includes("<script") && !text.includes("<style");
    });
  }

  // Whether the browser is still on the entry a popstate the shell recorded went to: by key where
  // the browser gives one, which replaceState keeps, else by address.
  static #isOnRecordedEntry(recordedPopstate) {
    return recordedPopstate.key !== null
      ? globalThis.navigation?.currentEntry?.key === recordedPopstate.key
      : window.location.href === recordedPopstate.href;
  }

  static #isPageModuleRegistered(pageModule) {
    return $.#registeredPageModules.has(Type.atomToString(pageModule));
  }

  // A fetched page that won't be mounted lets go of the receipts its request claimed, which the
  // registry would otherwise keep updating until the next mount.
  static #releaseClaimOf(payload) {
    const claim = payload?.claimedSubReceipts;

    if (claim) {
      App.subscriptionReceiptRegistry.releaseClaim(claim);
    }
  }

  static #releasePrefetchClaim(mapValue) {
    $.#releaseClaimOf(mapValue?.payload);
  }

  static #isPrefetchPageTimedOut(mapKey) {
    return (
      Date.now() - Hologram.prefetchedPages.get(mapKey).timestamp >
      Config.fetchPageTimeoutMs
    );
  }

  // Whether two addresses differ in their fragment at most.
  static #isSameDocumentAddress(url, otherUrl) {
    const address = new URL(url);
    const otherAddress = new URL(otherUrl);

    address.hash = "";
    otherAddress.hash = "";

    return address.href === otherAddress.href;
  }

  // Whether the snapshot was taken for the identity the tab is in now. A snapshot this document
  // took must be of the period that lasts now: the identity must not have changed since its page
  // was put on screen, not even to change back. A snapshot another document took names a period
  // of that document's, and is compared by the tag it was stamped with, as at boot (see
  // isDocumentSnapshotRestorable). Popstate reaches those too: a reloaded document keeps the
  // history entries the document before it pushed, and their snapshots are in storage. The tag
  // is trusted only while the document's first period lasts, the tag the server rendered it with:
  // after any change a response that left before it can have put an old tag back.
  static #isSnapshotOfCurrentIdentity(pageSnapshot) {
    const {identityPeriod, identityTag} = pageSnapshot;

    if (IdentityTracker.isOwnPeriod(identityPeriod)) {
      return IdentityTracker.isCurrent(identityPeriod);
    }

    return (
      IdentityTracker.isCurrent(IdentityTracker.documentPeriod) &&
      IdentityTracker.isCurrentTag(identityTag)
    );
  }

  // Whether the snapshot is of the page the server sent in this document. One URL can be answered
  // with the page it names and with an error page in its place, so the document of an entry gone
  // back or forward to can hold another page than the one that was left there, and lacks that
  // page's bundle. An error page for several statuses is another page under another status, its
  // only param. A document with no boot data has no page.
  static #isSnapshotOfDocumentPage(pageSnapshot) {
    const bootData = $.#bootData;

    if (bootData === null) {
      return false;
    }

    const pageModule = Deserializer.deserialize(bootData.pageModule);
    const requestedPage = $.#deserializeRequestedPage(bootData.requestedPage);

    // A snapshot or document without a requested page gives undefined.
    const requestedPageModuleName = (page) =>
      page ? Type.atomToString(page.pageModule) : undefined;

    if (
      Type.atomToString(pageSnapshot.pageModule) !==
        Type.atomToString(pageModule) ||
      requestedPageModuleName(pageSnapshot.requestedPage) !==
        requestedPageModuleName(requestedPage)
    ) {
      return false;
    }

    return (
      requestedPage === null ||
      Interpreter.isStrictlyEqual(
        pageSnapshot.pageParams,
        Deserializer.deserialize(bootData.pageParams),
      )
    );
  }

  // Whether a snapshot Back or Forward is about to restore was taken with code other than the
  // code the page would run on now, or the tab holds the page's code in an older version: either
  // way, the page is loaded afresh instead.
  //
  // In every build the snapshot's runtime, data model and chunks are compared with the document's,
  // and its page bundle with the one the tab holds for the page, with no round trip. When the tab
  // holds none, the page bundle is compared with the server's answer once the tab asks which
  // bundle serves the page (see handlePopstateEvent), so it passes here.
  //
  // Where live reload runs, the server is asked which bundle serves the page now instead, since
  // the page's code changes under a tab that holds it; if no answer comes, the snapshot is checked
  // as in every build. An error page's snapshot is always outdated there. The page it stands in for
  // decided to deny the request, and the snapshot doesn't hold which code of that page decided, so
  // the requested page is asked for again, which also runs its middleware with its current code.
  static async #isSnapshotOutdated(pageSnapshot) {
    const isOutdatedLocally = () => {
      const pageModule = pageSnapshot.pageModule;

      const pageDigest = $.#isPageModuleRegistered(pageModule)
        ? LiveReload.heldPageDigest(pageModule)
        : (pageSnapshot.pageDigest ?? null);

      return !LiveReload.snapshotMatches(
        pageSnapshot,
        pageDigest,
        $.#runtimeDigest(),
        $.#dataModelBundleDigest(),
        $.#chunksDigest(),
      );
    };

    if (!globalThis.Hologram.config.liveReload) {
      return isOutdatedLocally();
    }

    if (pageSnapshot.requestedPage) {
      return true;
    }

    let currentPageDigest;

    try {
      currentPageDigest = await Client.fetchPageDigest(pageSnapshot.pageModule);
    } catch {
      return isOutdatedLocally();
    }

    return (
      !LiveReload.snapshotMatches(
        pageSnapshot,
        currentPageDigest,
        $.#runtimeDigest(),
        $.#dataModelBundleDigest(),
        $.#chunksDigest(),
      ) ||
      LiveReload.holdsOldPageBundle(pageSnapshot.pageModule, currentPageDigest)
    );
  }

  // Fetches the chunks the given snapshot was taken with, unless the tab has them, and answers
  // whether they are all in. The state a snapshot holds can carry values of struct types, and
  // their modules, whose struct functions and protocol implementations only those chunks have, so
  // it cannot be restored without them.
  //
  // Unlike every other digest the tab asks for, these were not named by the server just now: a
  // snapshot can be older than the build that serves the app, which no longer has the files. So
  // one that fails to load is no error here, and the caller goes on without the snapshot.
  static async #loadSnapshotChunks(pageSnapshot) {
    // A snapshot taken before snapshots saved their chunks holds none.
    const digests = pageSnapshot.chunkDigests ?? [];

    $.#restoresInFlight.add(digests);
    $.requestChunks(digests);

    try {
      await ScriptRegistry.whenLoaded(digests);

      return true;
    } catch {
      return false;
    } finally {
      $.#restoresInFlight.delete(digests);
    }
  }

  // What the page was mounted with, left behind by the script the server wrote into the page.
  // A navigation reaches it the same way a document load does, by patching in the page the
  // server described, that script included.
  // A navigation carries the mount data as payload fields, which #showNewPage decodes and holds.
  // Shows the page of the history entry the browser went to as the server renders it now, when the
  // entry's snapshot cannot be restored. The page is asked for the way a navigation asks for one,
  // and goes into the entry that exists already. Nothing of the tab is given up for it: the
  // runtime, the realtime stream and the instance id stay.
  //
  // The fetch is a round trip, and a navigation the visitor began meanwhile takes over from it even
  // before its own page has arrived to move the epoch on: a click on a link, or a page an action
  // put.
  static async #loadHistoryEntryPage(
    historyEntryId,
    pageSnapshot,
    epoch,
    navigation,
  ) {
    const isSuperseded = () =>
      Math.max($.domEpoch, $.registryEpoch) !== epoch ||
      $.navigationCount !== navigation;

    // A mount still waiting belongs to a navigation this one supersedes.
    MountGate.cancel();
    MountGate.require([]);

    // A document that hasn't rendered has no tree to patch a fetched page onto, and its memory can
    // already hold rows of the user the snapshot was for. The server renders the entry afresh.
    if (Hologram.virtualDocument === null) {
      Hologram.reloadBrowserLocation();
      return;
    }

    // What the browser shows for the entry already, query string and fragment included.
    const {hash, pathname, search} = window.location;
    const pagePath = `${pathname}${search}${hash}`;

    // The entry of an error page is asked for by the page requested in the first place, whose
    // middleware then runs again.
    const {pageModule, pageParams} = pageSnapshot.requestedPage ?? pageSnapshot;
    const toParam = Type.tuple([pageModule, pageParams]);

    try {
      await Client.fetchPage(
        toParam,
        (payload) =>
          // The page on its way is a later navigation's by now.
          isSuperseded()
            ? $.#releaseClaimOf(payload)
            : Hologram.loadNewPage(pagePath, payload, 0, historyEntryId),
        // Reloaded rather than replaced with the path: the address bar shows the entry's URL
        // already, and a replace to it is a jump within the document when it has a fragment.
        () => {
          if (isSuperseded()) {
            return;
          }

          $.#loadAfresh(navigation, null);
        },
      );
    } catch (error) {
      // The mount that would have closed this transition is never going to run.
      if (!isSuperseded()) {
        $.deadEpochs.add(epoch);
      }

      throw error;
    }
  }

  // The data layer's part of the mount data, for a document whose first mount restores a snapshot
  // and so reads no mount data. It belongs to the document rather than to the state: who the
  // document was rendered for, the rows its render read, the point it read them at with the digest
  // of the sync tokens the point was worked out under, and the rebuild its node knew. A new
  // document's database starts with none of them, so without them the restored page would act as
  // nobody - its queries and checks answered for an anonymous session, its writes made by nobody,
  // and its stored rows cleared as somebody else's - and read none of the rows the server just
  // sent.
  static #ingestBootData() {
    Hologram.dataLayer?.ingestMountData({
      actorEntityId: $.#bootData.actorEntityId,
      actorKey: $.#bootData.actorKey,
      identityPeriod: IdentityTracker.documentPeriod,
      syncCountTypes: $.#bootData.syncCountTypes,
      syncCounts: $.#bootData.syncCounts,
      syncLazyKeys: $.#bootData.syncLazyKeys,
      syncPoint: $.#bootData.syncPoint,
      syncRebuildSeq: $.#bootData.syncRebuildSeq,
      syncRows: $.#bootData.syncRows,
      syncTokensDigest: $.#bootData.syncTokensDigest,
    });

    // The data layer's boot may have read the actor through the whole mount data, which only a
    // mount that reads it lets go of.
    $.#mountData = null;
  }

  // Whether this document's data layer is still waiting for its first mount, which is what reads
  // the store. Only a document with a boot data block has one to take in.
  static #isFirstMountPending() {
    return (
      $.#bootData !== null && Hologram.dataLayer?.isStoreRestored === false
    );
  }

  // A loaded document has no payload, so it carries the same values in its boot data block.
  static #loadMountData(isPageModuleRegistered) {
    const mountData = $.#mountData ?? $.#bootMountData();

    $.#mountData = null;

    Hologram.#pageModule = mountData.pageModule;
    Hologram.#loadingPageModule = null;
    Hologram.#pageParams = mountData.pageParams;
    Hologram.#requestedPage = mountData.requestedPage;

    $.pageIdentityPeriod = mountData.identityPeriod ?? null;
    $.#recordPageUserSeal($.pageIdentityPeriod);
    $.#recordReceiptsPeriod($.pageIdentityPeriod);

    // A page whose code the tab holds keeps it, whatever digest the server serves it under now.
    if (!isPageModuleRegistered) {
      LiveReload.recordPageBundle(mountData.pageModule, mountData.pageDigest);
    }

    ComponentRegistry.populate(mountData.componentRegistry);

    // Before the first render, so that a prop reading a query answers from the database rather
    // than from nothing.
    Hologram.dataLayer?.ingestMountData(mountData);

    return mountData;
  }

  static #maybeInitAssetPathRegistry() {
    if (AssetPathRegistry.entries === null) {
      AssetPathRegistry.populate(globalThis.Hologram.assetManifest);
    }
  }

  static #mountPage(isPageModuleRegistered = false) {
    // Nothing pending from the page the user left is dropped here. It is dropped at the instant
    // the user leaves instead - in #showNewPage and handlePopstateEvent - which is the last
    // point at which every pending timer provably belongs to the page being left.
    //
    // Whichever pointer ran ahead during the transition, the mount is where they converge. The
    // registry answers for the mounted page from here. The epoch of what is displayed follows in
    // the frame of the mount's first render, which is what replaces the markup on screen: after a
    // history restore the left page's markup stays up, with its bindings, until then, and a click
    // on it must still carry the left page's epoch.
    const epoch = Math.max($.domEpoch, $.registryEpoch);
    $.registryEpoch = epoch;

    // Nothing runs until the first render below has written the props - see the flag.
    $.isMounting = true;

    let mountData = null;

    // The mount data can say the page was rendered for another user than the one the tab had - a
    // login made outside Hologram - and taking it in moves the count of changes of the logged-in
    // user. The tab can also have taken up that user while the page's code loaded, from the stream
    // or a handshake. What the page's own scripts dispatched during the transition was dispatched
    // for that page, so it is recorded as of the user the mount takes up (see #isOfCurrentUser),
    // counting from when the page's epoch began. A mount whose epoch no navigation noted counts
    // from here.
    const actorKeyChangesBefore =
      $.#mountEpochStart?.epoch === epoch
        ? $.#mountEpochStart.actorKeyChanges
        : $.#actorKeyChanges();

    if ($.#shouldLoadMountData) {
      // A navigation's mount data is held by now. Otherwise the mount reads the boot data block's,
      // which the data layer's boot may have read already.
      $.isServedStateMounted = $.#mountData?.isServedState ?? true;
      mountData = Hologram.#loadMountData(isPageModuleRegistered);
    } else {
      $.isServedStateMounted = false;
      $.#shouldLoadMountData = true;

      // A restored page has no mount data to take in, which tells the data layer otherwise.
      Hologram.dataLayer?.mountRestoredPage();
    }

    const actorKeyChangesAfter = $.#actorKeyChanges();

    $.#mountedUserChange =
      actorKeyChangesAfter === actorKeyChangesBefore
        ? null
        : {
            epoch: epoch,
            before: actorKeyChangesBefore,
            after: actorKeyChangesAfter,
          };

    if (!isPageModuleRegistered) {
      $.#registerPageModule($.#pageModule);
    }

    Hologram.#maybeInitAssetPathRegistry();

    Hologram.prefetchedPages.clear();
    App.subscriptionReceiptRegistry.releaseClaims();

    // What arrived during the transition waits behind the mount's own actions, so that a page
    // starts the same way however it was reached: on a document load the page's script dispatches
    // into the shim's buffer, which is enqueued below, after the server inits' actions.
    const waitingEntries = ActionQueue.drain();

    Hologram.queueActionsFromServerInits();

    if (mountData) {
      Hologram.queueSelfEchoes(mountData.selfEchoes);

      // A fetched page's adds and drops were worked out from the receipts its request claimed.
      // Whatever went into the registry since was the left page's - a late command's reply, or
      // one made after a prefetch - and the page mounted now holds none of it.
      if (mountData.claimedSubReceipts) {
        App.subscriptionReceiptRegistry.populate(mountData.claimedSubReceipts);
      }

      App.subscriptionReceiptRegistry.merge(
        mountData.subReceiptAdds,
        mountData.subReceiptDrops,
      );
    }

    Hologram.#enqueuePendingJsInteropActions();

    ActionQueue.append(waitingEntries);

    // Taken here rather than in the frame below, by which time a later navigation may have put its
    // own in place.
    const serverError = $.#serverError;
    $.#serverError = null;

    window.requestAnimationFrame(() => {
      // The render below is what puts the mounted page's markup on screen (see the top of
      // #mountPage), so the displayed epoch catches up here. Before the render rather than after
      // it: the patch runs the inline scripts it inserts, and what they dispatch is the mounted
      // page's. A click on the left page's markup happened before this frame and carries its own
      // epoch. A navigation started since may have moved the displayed epoch further on, and
      // keeps it.
      $.domEpoch = Math.max($.domEpoch, epoch);

      // A restored page replaces the markup of the page left only here. Before the render, as in
      // #showNewPage.
      ServerErrorOverlay.hide();

      // The registry arrives with every struct's props empty - this render is what writes them, so
      // that the payload doesn't carry each prop value a second time - which is one more reason
      // nothing above may run a handler before this call, and why the queue is held until it is
      // done.
      try {
        $.render();
      } finally {
        // A template expression is app code and can raise, so the flag is cleared on the way out
        // either way. Leaving it set would hold every action from here on.
        $.isMounting = false;
        $.isPageShown = false;

        // After the render, so that the patch can't touch the overlay, and also when the render
        // raised, since the server's exception is still the first thing to look at. A navigation
        // that has put another page on screen since leaves nothing to show it over.
        if (
          serverError !== null &&
          $.domEpoch === epoch &&
          globalThis.Hologram.config.errorOverlay
        ) {
          ServerErrorOverlay.show(serverError);
        }
      }

      if ($.#scrollPosition) {
        window.scrollTo($.#scrollPosition[0], $.#scrollPosition[1]);
        $.#scrollPosition = null;
      }

      GlobalRegistry.set("mountedPage", Interpreter.inspect($.#pageModule));

      Hologram.#runActions();
    });
  }

  // Tested implicitely in feature tests
  static async #navigateToPage(toParam) {
    const pagePath = $.#buildPagePath(toParam);

    // The navigation begins here rather than when the page arrives: the fetch is a round trip,
    // and going back or forward meanwhile, or asking for another page, takes over from it.
    const navigation = $.#beginNavigation();
    const isTakenOver = () => $.navigationCount !== navigation;

    if ($.#isStopped()) {
      return $.#loadAfresh(navigation, pagePath);
    }

    return Client.fetchPage(
      toParam,
      (payload) =>
        isTakenOver()
          ? $.#releaseClaimOf(payload)
          : Hologram.loadNewPage(pagePath, payload),
      () => {
        if (isTakenOver()) {
          return;
        }

        $.#loadAfresh(navigation, pagePath);
      },
    );
  }

  // Whether the URL is the one the address bar shows, fragments aside.
  static #isAddressBarUrl(url) {
    const target = new URL(url, window.location.href);
    const shown = window.location;

    return (
      target.origin === shown.origin &&
      target.pathname === shown.pathname &&
      target.search === shown.search
    );
  }

  // Whether a navigation loads the next page afresh: the server stopped serving this tab after a
  // deploy, or serves it across models, its next page being the new build's (see
  // DataLayer.stopped).
  static #isStopped() {
    return Hologram.dataLayer?.stopped() === true;
  }

  // How the tab leaves this document for a page it can't show in-app: a response a page's
  // middleware wrote itself, a target outside the app, a page whose held code a live reload has
  // replaced, a page from a server of another build, or any page once the server stopped serving
  // this tab after a deploy or serves it across models, the next page being another build's code.
  // Only a stopped tab shows the reload notice. Nothing the person was doing is lost, once what they
  // wrote is in the store, which is waited for first, up to a deadline (see DataLayer.saved). A
  // navigation begun meanwhile takes over.
  //
  // A page meant for the history entry the browser is on goes into that entry rather than a new
  // one, so the browser lands where the server sent it rather than asking for a redirect again.
  // Given no path, the entry is reloaded as it stands.
  static async #loadAfresh(navigation, pagePath, isInEntry = false) {
    await Hologram.dataLayer?.saved();

    if ($.navigationCount !== navigation) {
      return;
    }

    if (pagePath === null) {
      Hologram.reloadBrowserLocation();
    } else {
      $.#handToBrowser(pagePath, isInEntry);
    }
  }

  // The page on screen stands under the URL the address bar shows. A popstate still to come by then
  // is one that app code stopped.
  static #markPageAtLocation() {
    $.isPageAtLocation = true;
    $.isPopstateComing = false;
    $.pageUrl = $.#entryUrl();
  }

  // Mounts the page once the scripts it requires are loaded (see MountGate): at once when they
  // are, and otherwise when the last of them announces itself.
  //
  // The navigation is the one under way now, which the mount closes. One the visitor began while
  // the scripts loaded takes over from it, so a page asked for again for the user signed in since
  // doesn't replace the page that navigation asked for.
  static #mountWhenReady(isPageModuleRegistered) {
    const navigation = $.navigationCount;

    MountGate.mountWhenReady(() => {
      if ($.#isMountOfPreviousUser()) {
        $.#loadHistoryEntryPage(
          $.historyId,
          {
            pageModule: $.#mountData?.pageModule ?? $.#pageModule,
            pageParams: $.#mountData?.pageParams ?? $.#pageParams,
            requestedPage: $.#mountData
              ? $.#mountData.requestedPage
              : $.#requestedPage,
          },
          Math.max($.domEpoch, $.registryEpoch),
          navigation,
        );

        return;
      }

      try {
        Hologram.#mountPage(isPageModuleRegistered);
      } catch (error) {
        Hologram.dataLayer?.reconnectIfFollowed();
        $.#failBoot();

        if (error instanceof HologramBoxedError) {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.name = error.type;
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.message = error.text;
        }

        throw error;
      }

      // After the mount, so that the rows the page itself carried are already in. Of a row both
      // hold, the stored record stays, unless the tab leads from the stored place and that place
      // isn't past the point the page's render read at, under the same digest of the sync tokens
      // (see LocalDatabase.restore). Before the connect, so the stream is greeted with the place
      // this browser had already been brought up to rather than with nothing.
      Hologram.dataLayer?.restore();

      // SSE must open AFTER `#mountPage()` because the handshake payload
      // includes the receipts merged from the mount data's `subReceiptAdds` -
      // connecting earlier would send an empty receipts list.
      Sse.start();

      if (!$.isSessionSnapshotMoveStarted) {
        $.isSessionSnapshotMoveStarted = true;
        $.moveSessionSnapshots();
      }
    });
  }

  // Moves the copy of a snapshot in session storage to OPFS, and answers whether the move can go on
  // to the next one. Never rejects, since the key's next write waits for it. The copy is read only
  // here, when the key's turn comes: a save that the turn waited for has removed an older copy.
  static async #moveSessionSnapshot(snapshotKey) {
    try {
      // A key with no URL hash was written before snapshots were kept by URL, and is looked up no
      // more. The history ids Hologram makes are UUIDs, which hold no underscore.
      if (
        !snapshotKey.slice($.#PAGE_SNAPSHOT_KEY_PREFIX.length).includes("_")
      ) {
        sessionStorage.removeItem(snapshotKey);
        return true;
      }

      // An id from a state app code gave an entry can make a key that can't name a file, like one
      // with a slash. Only keys that surely can are moved, so that none stops the move of the others.
      if (!/^[\w-]{1,255}$/.test(snapshotKey)) {
        return true;
      }

      const serializedPageSnapshot = sessionStorage.getItem(snapshotKey);

      if (serializedPageSnapshot === null) {
        return true;
      }

      await $.#writeSnapshotFile(snapshotKey, serializedPageSnapshot);

      // A copy this document wrote on beforeunload is left to the next document, since a save made
      // before it that waits behind this move would put its older state in the file. Another document
      // can have written a newer copy, while this one was in the back/forward cache.
      if (
        !$.#unloadSnapshotSaves.has(snapshotKey) &&
        sessionStorage.getItem(snapshotKey) === serializedPageSnapshot
      ) {
        sessionStorage.removeItem(snapshotKey);
      }

      return true;
    } catch {
      // Nothing is lost, as the copy stays in session storage.
      return false;
    }
  }

  // The browser's record of how the document was loaded, or undefined where it keeps none.
  static #navigationTiming() {
    return "getEntriesByType" in performance
      ? performance.getEntriesByType("navigation")[0]
      : undefined;
  }

  // A new history entry id. The prefix tells Hologram's ids from states scripts push (see
  // #isMissedPress).
  static #newHistoryId() {
    return `${$.#HISTORY_ID_PREFIX}${Utils.uuidv7()}`;
  }

  // Notes the count of changes of the logged-in user as the given epoch, the one a navigation's
  // page mounts under, begins (see #mountEpochStart).
  static #noteMountEpochStart(epoch) {
    $.#mountEpochStart = {epoch: epoch, actorKeyChanges: $.#actorKeyChanges()};

    // The last mount's change of user is spent: what was dispatched for its page now belongs to a
    // page that has been left.
    $.#mountedUserChange = null;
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

  // Mirrors Hologram.Router.Helpers.page_bundle_path/2
  static #pageBundlePath(pageModule, pageDigest) {
    return `/hologram/page-${Interpreter.moduleExName(pageModule)}-${pageDigest}.js`;
  }

  // Goes where a page's middleware or init/3 said to go instead, by asking for the page it named.
  //
  // A target outside the app carries no page to ask for, so the browser takes it. The hop limit is
  // there because a redirect can point at a page that redirects again: a cycle would otherwise
  // fetch forever, silently.
  //
  // The hop is a round trip, and a navigation begun meanwhile takes over from it, as it would from
  // the page's frame (see loadNewPage).
  static #followRedirect(payload, hopCount, historyEntryId, navigation) {
    if (!payload.pageModule) {
      return $.#loadAfresh(navigation, payload.to, historyEntryId !== null);
    }

    const toParam = Type.tuple([
      Deserializer.deserialize(payload.pageModule),
      Deserializer.deserialize(payload.pageParams),
    ]);

    return $.#fetchNextPage(
      toParam,
      payload.to,
      hopCount,
      historyEntryId,
      navigation,
    );
  }

  // Asks again for a page that was described for an identity that has since changed, once it's
  // known who is signed in, so that the page shown is the one the server renders for them, with
  // its middleware run for them. The same request that got the payload, so a redirect leads where
  // it leads now.
  static async #fetchForCurrentIdentity(
    payload,
    pagePath,
    hopCount,
    historyEntryId,
    navigation,
  ) {
    await Client.settleIdentity();

    if ($.navigationCount !== navigation) {
      return null;
    }

    return $.#fetchNextPage(
      payload.fetchedPage,
      pagePath,
      hopCount,
      historyEntryId,
      navigation,
    );
  }

  static #fetchNextPage(
    toParam,
    pagePath,
    hopCount,
    historyEntryId,
    navigation,
  ) {
    if (hopCount >= $.#MAX_REDIRECT_HOPS) {
      throw new HologramRuntimeError(
        `Too many redirects (over ${$.#MAX_REDIRECT_HOPS}), last one to: ${pagePath}`,
      );
    }

    const isTakenOver = () => $.navigationCount !== navigation;

    return Client.fetchPage(
      toParam,
      (nextPayload) =>
        isTakenOver()
          ? $.#releaseClaimOf(nextPayload)
          : Hologram.loadNewPage(
              pagePath,
              nextPayload,
              hopCount + 1,
              historyEntryId,
            ),
      () => {
        if (isTakenOver()) {
          return;
        }

        $.#loadAfresh(navigation, pagePath, historyEntryId !== null);
      },
    );
  }

  // Puts the start of the document in the given state, and tells the popstates waiting for it.
  static #settleBoot(state) {
    $.bootState = state;

    const waiters = $.bootStateWaiters;
    $.bootStateWaiters = [];
    waiters.forEach((waiter) => waiter(state));
  }

  // Puts the page the server described on screen, before any of that page's own code has arrived.
  //
  // The payload carries the render the server performed, so patching it into the document shows
  // the page a round trip after it was asked for, rather than a round trip plus a bundle plus a
  // render. What the patch puts on screen is inert - the tree carries no event bindings - until
  // the mount below renders the page for itself and adopts these nodes, which is what the keys
  // both renders agree on are for.
  //
  // The scripts the server would have served with the page ride in the tree and are patched in
  // with everything else, so the inline script leaving the mount data behind runs here, the same
  // way it runs when the browser loads a document. The page's own bundle is the exception, taken
  // out by #dropPageBundleScript.
  //
  // A page this client has already run needs no bundle at all, so it mounts as soon as the patch
  // is done. Otherwise the bundle is fetched, and running it announces the page is ready to
  // mount.
  static #showNewPage(payload) {
    // What an earlier page buffered and never got to dispatch belongs to that page, and that
    // page is being left too. The buffer predates stamping - a document load fills it before the
    // runtime exists - so it is the one queue the epoch cannot speak for, and it is emptied by
    // hand.
    $.pendingJsInteropActions = [];

    // This line is the last instant that is still only the page being left - nothing of the
    // destination is on screen, none of its listeners are attached, none of its scripts have run
    // - so everything armed here provably belongs to the page being left.
    $.#disarmLeftPage();

    // What was awaiting belongs to the page being left, and the destination may hold the same
    // cids. Emptied here for the same reason the timers are cancelled here.
    $.#awaitingTargets.clear();

    // The patch below puts the destination's markup on screen and runs its scripts, so the epoch
    // of what is displayed advances here, ahead of the registry - the mount brings the registry
    // level. What the destination's script dispatches from here on carries that epoch and waits
    // for the mount, while everything armed before this line belongs to the page being left.
    $.domEpoch = Math.max($.domEpoch, $.registryEpoch) + 1;
    $.#noteMountEpochStart($.domEpoch);

    const pageModule = Deserializer.deserialize(payload.pageModule);
    const isPageModuleRegistered = $.#isPageModuleRegistered(pageModule);

    // Whether or not the tab holds the page's code, a live reload of it before the mount reloads
    // the tab (see LiveReload.handleReload()).
    $.#loadingPageModule = pageModule;

    // The fetch is started before the patch, which is local work, so the network has a head start
    // on it. Nothing the bundle does can run before the patch is done, since it cannot execute
    // until this frame's work ends.
    //
    // The mount waits for the page's bundle, unless the tab holds the page's code already, and for
    // the chunks the page needs: the ones it preloads and the ones its state holds values for.
    const chunkDigests = payload.chunks ?? [];

    if (isPageModuleRegistered) {
      MountGate.require(chunkDigests);
    } else {
      MountGate.require([payload.pageDigest, ...chunkDigests]);
      $.#requestPageBundle(pageModule, payload.pageDigest);
    }

    $.requestChunks(chunkDigests);

    // What a restore left for the mount was abandoned, or this page wouldn't have come.
    $.#scrollPosition = null;
    $.#shouldLoadMountData = true;

    // Readable before the patch, rather than as a side effect of a script the patch inserts and
    // the browser then runs. The page module is already decoded above, so it is reused. A payload
    // with no identity period gives a page whose snapshot is never restored.
    // The data-layer values travel as plain JSON rather than as serialized terms, as they do in the
    // boot data block: the local database reads them, not compiled code. A server that predates
    // them sends none, which the mount reads as nothing to ingest.
    $.#mountData = {
      actorEntityId: payload.actorEntityId,
      actorKey: payload.actorKey,
      claimedSubReceipts: payload.claimedSubReceipts ?? null,
      componentRegistry: Deserializer.deserialize(payload.componentRegistry),
      identityPeriod: payload.identityPeriod ?? null,
      pageDigest: payload.pageDigest,
      pageModule: pageModule,
      pageParams: Deserializer.deserialize(payload.pageParams),
      requestedPage: $.#deserializeRequestedPage(payload.requestedPage),
      selfEchoes: Deserializer.deserialize(payload.selfEchoes),
      subReceiptAdds: Deserializer.deserialize(payload.subReceiptAdds),
      subReceiptDrops: Deserializer.deserialize(payload.subReceiptDrops),
      syncCountTypes: payload.syncCountTypes,
      syncCounts: payload.syncCounts,
      syncLazyKeys: payload.syncLazyKeys,
      syncPoint: payload.syncPoint,
      syncRebuildSeq: payload.syncRebuildSeq,
      syncRows: payload.syncRows,
      syncTokensDigest: payload.syncTokensDigest,
    };

    $.#serverError = payload.serverError ?? null;

    // See: docs/navigation_payload_wire_format.md
    const tree = Renderer.decodeTree(payload.tree);
    const newVirtualDocument = Renderer.renderTree(tree);

    $.#dropPageBundleScript(newVirtualDocument, pageModule, payload.pageDigest);

    // This patch is where the destination appears, so it is where its autofocus lands - in the
    // same frame as its markup, with no window in which the user could focus a field only to
    // have the mount's render move focus away later. The mount's render then sees the attribute
    // on both sides of every element it keeps, and leaves focus alone.
    Renderer.isPageArrival = true;
    Renderer.resetFocusCandidates();

    // The overlay belongs to the page being left. Taken down before the patch, since taking it down
    // gives the body back the scrolling that page had, and the patch may set the destination's.
    ServerErrorOverlay.hide();

    Hologram.virtualDocument = Vdom.patchVirtualDocument(
      Hologram.virtualDocument,
      newVirtualDocument,
    );

    Renderer.settleFocus(false);
    $.isPageShown = true;

    // A page whose code the tab holds mounts now. The mount of any other waits for its bundle to
    // announce itself.
    $.#mountWhenReady(isPageModuleRegistered);
  }

  // Deps: [:maps.get/2, :maps.get/3, :maps.put/3]
  // startedComponentStruct is the struct the action started with (see
  // ComponentRegistry.putComponentStruct).
  static #processActionResult(
    resultComponentStruct,
    batch,
    startedComponentStruct,
    componentModule,
    name,
    target,
    startTime,
    epoch,
    actorKeyChanges,
  ) {
    // Checked against the module that ran the action, before anything in the result takes effect,
    // so an action that fails it changes nothing: its rows are dropped with it, as for an action
    // that raises.
    try {
      Renderer.validateDeclaredState(
        Erlang_Maps["get/2"](Type.atom("state"), resultComponentStruct),
        Interpreter.moduleProxy(componentModule),
        `action ${Interpreter.inspect(name)}`,
      );
    } catch (error) {
      Hologram.dataLayer?.discardBatch(batch);

      throw error;
    }

    // Sealed BEFORE the render below, so the one frame that follows shows the action's state
    // change and its data change together - which is the whole point of the batch boundary being
    // the action.
    Hologram.dataLayer?.closeBatch(batch);

    let nextAction;
    let nextPage;
    let renderError;

    try {
      nextAction = Erlang_Maps["get/2"](
        Type.atom("next_action"),
        resultComponentStruct,
      );

      nextPage = Erlang_Maps["get/2"](
        Type.atom("next_page"),
        resultComponentStruct,
      );

      let nextCommand = Erlang_Maps["get/2"](
        Type.atom("next_command"),
        resultComponentStruct,
      );

      if (!Type.isNil(nextCommand)) {
        if (
          Type.isNil(Erlang_Maps["get/2"](Type.atom("target"), nextCommand))
        ) {
          nextCommand = Erlang_Maps["put/3"](
            Type.atom("target"),
            target,
            nextCommand,
          );
        }

        // A next command belongs to the page its action belonged to, like a next action below, so
        // its reply is dropped if that page has been left by the time it lands. An action that was
        // awaiting while someone logged in or out sends none: the server would run it as the new
        // user, with what the action had for the previous one.
        if ($.#isOfCurrentUser(epoch, actorKeyChanges)) {
          Client.sendCommand(nextCommand, epoch);
        } else {
          console.warn(
            "Hologram: dropped a command an action sent after the logged-in user changed:",
            Interpreter.inspect(
              Erlang_Maps["get/2"](Type.atom("name"), nextCommand),
            ),
          );
        }
      }

      let savedComponentStruct = Erlang_Maps["put/3"](
        Type.atom("next_action"),
        Type.nil(),
        resultComponentStruct,
      );

      savedComponentStruct = Erlang_Maps["put/3"](
        Type.atom("next_command"),
        Type.nil(),
        savedComponentStruct,
      );

      ComponentRegistry.putComponentStruct(
        target,
        savedComponentStruct,
        startedComponentStruct,
      );

      globalThis.Hologram.isProfilingEnabled = false;

      $.#recordTiming({
        kind: "action",
        name: Type.atomToString(name),
        ms: performance.now() - startTime,
      });

      console.log(
        "Hologram: action",
        `:${Type.atomToString(name)}`,
        "executed in",
        PerformanceTimer.diff(startTime),
      );

      try {
        Hologram.render();
      } catch (error) {
        if (!Hologram.dataLayer?.isRenderedForPreviousUser) {
          throw error;
        }

        // The page can't render for the user the tab moved to, say after a logout, and this action
        // may be the one that leaves it. So what it asks for next is done before the error is
        // raised.
        renderError = error;
      }
    } finally {
      // After the render rather than before it: what the user sees does not wait on the network.
      // And in a finally, so that a sealed batch is sent whatever raises after the seal.
      Hologram.dataLayer?.flush();
    }

    if (!Type.isNil(nextAction)) {
      if (Type.isNil(Erlang_Maps["get/2"](Type.atom("target"), nextAction))) {
        nextAction = Erlang_Maps["put/3"](
          Type.atom("target"),
          target,
          nextAction,
        );
      }

      const delay = Erlang_Maps["get/3"](
        Type.atom("delay"),
        nextAction,
        Type.integer(0),
      );

      // A next action belongs to whatever page its parent belonged to, so it inherits the
      // parent's stamp rather than reading the epoch afresh. That matters when the next action
      // has a delay: its timer can fire after a navigation, and the inherited stamp is what makes
      // it drop instead of landing on a page that never produced it. (A parent that settles after
      // a navigation never gets this far - executeAction drops its whole result.) It inherits the
      // parent's count of changes of the logged-in user too, so a parent that was awaiting while
      // someone logged in or out doesn't hand an action to the new user.
      //
      // A next action with no delay runs before the browser paints, so that two components a
      // chain changes are never painted disagreeing. The browser paints between tasks, and a
      // timer would start a new one. The walk that ran a synchronous parent takes the action
      // once the parent is done. An asynchronous parent resolves when no walk is running, and the
      // microtask starts one - a microtask runs before the paint, and an error raised in it is an
      // "error" event, the way a timer-driven action's is, not the rejection of the parent's
      // promise (see the result.finally in #runActions). After a synchronous parent the
      // microtask's walk finds nothing left to do. A chain with no delay doesn't yield until it
      // ends, so an action that puts itself again with no delay is an infinite loop.
      if (Type.isInteger(delay) && Type.integerToNumber(delay) === 0) {
        ActionQueue.enqueue(nextAction, epoch, actorKeyChanges);
        queueMicrotask(() => $.#runActions());
      } else {
        Hologram.scheduleAction(nextAction, epoch, actorKeyChanges);
      }
    }

    if (!Type.isNil(nextPage)) {
      $.#navigateToPage(nextPage);
    }

    if (renderError !== undefined) {
      throw renderError;
    }
  }

  // The page on screen acts for the user its period's responses were made for, whose seal its
  // commands carry, so that a command refused by the CSRF check is answered according to that user.
  static #recordPageUserSeal(identityPeriod) {
    globalThis.Hologram.pageUserSeal = IdentityTracker.sealOf(identityPeriod);
  }

  // The receipts the page brought were issued for the identity it was rendered for, and a page
  // that came with no period leaves it to the last handshake (see Sse.receiptsPeriod).
  static #recordReceiptsPeriod(identityPeriod) {
    if (identityPeriod !== null && identityPeriod !== undefined) {
      Sse.receiptsPeriod = identityPeriod;
    }
  }

  // Takes the address bar's URL as the page's, unless the browser has moved to another page's entry,
  // whose URL the address bar shows then.
  static #refreshPageUrl() {
    if ($.isPageAtLocation && !$.isPopstateComing) {
      $.pageUrl = $.#entryUrl();
    }
  }

  // Reads the list of entries the tab left untagged (see untaggedEntries) from session storage
  // again when it may have changed there (see untaggedEntriesMayBeStale), before the list is used.
  // A failed read keeps the list in memory, which a same-document return can still use. So does a
  // failed last write: the storage then lacks this document's own changes, which a read would
  // lose, and a change another document made in the meantime is the one lost instead.
  static #refreshUntaggedEntries() {
    if (!$.untaggedEntriesMayBeStale) {
      return;
    }

    $.untaggedEntriesMayBeStale = false;

    if ($.#hasUntaggedEntriesWriteFailed) {
      return;
    }

    try {
      const untaggedEntries = JSON.parse(
        sessionStorage.getItem($.#UNTAGGED_ENTRIES_KEY) ?? "{}",
      );

      $.untaggedEntries = new Map(Object.entries(untaggedEntries));
    } catch {
      // The list in memory stays.
    }
  }

  static #registerPageModule(pageModule) {
    $.#registeredPageModules.add(Type.atomToString(pageModule));
  }

  // One write to OPFS under a key at a time, in the order they were asked for. Saves under a key can
  // overlap, since the history id stays the same until the next page is shown, and two writes at
  // once can land in either order, so the earlier state could land last. The given function makes
  // the write, must not reject, and its answer is passed on.
  static async #queueSnapshotWrite(snapshotKey, makeWrite) {
    const previousWrite =
      $.#snapshotWrites.get(snapshotKey) ?? Promise.resolve();

    const write = previousWrite.then(makeWrite);

    $.#snapshotWrites.set(snapshotKey, write);

    const result = await write;

    if ($.#snapshotWrites.get(snapshotKey) === write) {
      $.#snapshotWrites.delete(snapshotKey);
    }

    return result;
  }

  static async #readPageSnapshot(snapshotKey) {
    // Try in-memory cache first (fastest) - returns deserialized object
    if ($.#pageSnapshots.has(snapshotKey)) {
      return $.#pageSnapshots.get(snapshotKey);
    }

    // Session storage second. A copy there is written on beforeunload, or when a write to OPFS
    // fails, both times with the page as it is then. A later save of the page that reaches OPFS
    // removes it, and so does the move the next document makes once it has mounted (see
    // moveSessionSnapshots). So the copy is never older than the one in OPFS, unless the
    // document died between a write to OPFS and the removal that follows it, or the tab started
    // with a copy of another's session storage. Until it is moved, an entry left through a
    // client-side navigation and later by a full page load has both, and the one in OPFS is the
    // older.
    let serializedSnapshot = null;

    // A browser that denies the page storage access throws on any use of session storage. The
    // copy in OPFS is then tried.
    try {
      serializedSnapshot = sessionStorage.getItem(snapshotKey);
    } catch (error) {
      console.error(
        "Failed to read page snapshot from session storage:",
        error,
      );
    }

    if (serializedSnapshot) {
      let deserializedSnapshot;

      // A stored snapshot that can't be read back counts as none, rather than Back failing for
      // good: the entry's page is then loaded afresh. The copy in OPFS is not tried, as it is the
      // older one.
      try {
        deserializedSnapshot = Deserializer.deserialize(serializedSnapshot);
      } catch (error) {
        console.error(
          "Failed to restore page snapshot from session storage:",
          error,
        );

        return null;
      }

      // Cache the deserialized snapshot in memory for faster subsequent access
      $.#pageSnapshots.set(snapshotKey, deserializedSnapshot);

      return deserializedSnapshot;
    }

    // OPFS last. A copy there that can't be read back counts as none too.
    try {
      const root = await navigator.storage.getDirectory();
      const fileHandle = await root.getFileHandle(snapshotKey, {create: false});
      const file = await fileHandle.getFile();
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const serializedOpfsSnapshot = await file.text();

      const deserializedSnapshot = Deserializer.deserialize(
        serializedOpfsSnapshot,
      );

      // Cache the deserialized snapshot in memory for faster subsequent access
      $.#pageSnapshots.set(snapshotKey, deserializedSnapshot);

      return deserializedSnapshot;
    } catch {
      return null;
    }
  }

  static async #readStoredEts() {
    const storageKey = $.#ETS_STORAGE_KEY;

    // Try OPFS first
    try {
      const root = await navigator.storage.getDirectory();
      const fileHandle = await root.getFileHandle(storageKey, {create: false});
      const file = await fileHandle.getFile();
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const serialized = await file.text();
      $.#adoptStoredEts(Deserializer.deserialize(serialized));
      return;
    } catch {
      // Fall through to session storage
    }

    // Fallback to session storage if OPFS fails
    const serialized = sessionStorage.getItem(storageKey);

    if (serialized) {
      try {
        $.#adoptStoredEts(Deserializer.deserialize(serialized));
      } catch (error) {
        console.error("Failed to restore ETS from session storage:", error);
        ERTS.ets = {}; // Reset to empty on deserialization failure
      }
    } else {
      // No stored state found, keep current (likely empty) state
    }
  }

  // Loads the document afresh in the history entry the tab is on, for a popstate the runtime
  // can't carry out. The next document checks a reload for a move no popstate was recorded for
  // (see takeOverPopstates). After a press found by address before the runtime started, a script's
  // push would then be taken for another press and load the page over and over, so that reload
  // leaves a note that the next document's load is no move of its own (see #takeReloadNote). Where
  // the note can't be stored, the entry is loaded through a replace, which is a new load and isn't
  // checked, but which is a jump within the document when the entry's URL has a fragment.
  static #reloadEntry(isFoundByAddress) {
    if (isFoundByAddress) {
      try {
        sessionStorage.setItem($.#RELOAD_NOTE_KEY, window.location.href);
      } catch {
        Hologram.replaceBrowserLocation(window.location.href);

        return;
      }
    }

    Hologram.reloadHistoryEntry();
  }

  // Takes out of the page the nodes Hologram.UI.Runtime renders for the first load only, which the
  // client render leaves out: the boot data block the boot data was read from, and the scripts
  // that loaded the runtime bundle, the data model bundle, the document's chunks and its page
  // bundle. Its inline script
  // has removed itself already. The block taken is the very one that was read, since another
  // block, one without the document's nonce, is some other tool's node. The page bundle is found
  // by the digest, not the page module, since a snapshot restore mounts the snapshot's page.
  //
  // A script still loading keeps loading when its element is removed. The scripts the runtime
  // requested since the document loaded are not taken out, as the element of a loaded script holds
  // nothing the page needs.
  static #removeBootNodes() {
    $.#bootDataBlock?.remove();
    $.#bootDataBlock = null;

    const paths = new Set(
      (globalThis.Hologram.initialChunkDigests ?? []).map((digest) =>
        $.#chunkBundlePath(digest),
      ),
    );

    ["hologram/data-model.js", "hologram/runtime.js"].forEach((staticPath) => {
      const path = globalThis.Hologram.assetManifest?.[staticPath];

      if (path) {
        paths.add(path);
      }
    });

    const pageDigest = globalThis.Hologram.initialPageDigest;
    const pageBundleSuffix = pageDigest ? `-${pageDigest}.js` : null;

    document.querySelectorAll("script[src]").forEach((script) => {
      // The attribute, as the property holds the absolute URL.
      const src = script.getAttribute("src");

      const isPageBundle =
        pageBundleSuffix !== null &&
        src.startsWith("/hologram/page-") &&
        src.endsWith(pageBundleSuffix);

      if (paths.has(src) || isPageBundle) {
        script.remove();
      }
    });
  }

  // Drops an entry from the list of the ones the tab left untagged (see untaggedEntries).
  static #removeUntaggedEntry(entryKey) {
    $.#refreshUntaggedEntries();
    $.untaggedEntries.delete(entryKey);
    $.#writeUntaggedEntries();
  }

  // Renders the page for the user the tab moved to, so that an action about to run reads the new
  // user's props (see DataLayer.isRenderedForPreviousUser).
  //
  // A render that raises doesn't stop the action, which may be the one that leaves a page that can't
  // render for the new user, say after a logout (see #processActionResult). A target it didn't
  // finish with has the session user it takes from the context read again (see
  // Renderer.refreshSessionUser). The render the move scheduled raises the same error, unless it
  // stands down for a navigation, and only once the tab is shown when it's hidden.
  static #renderForNewUser() {
    try {
      Hologram.render();
    } catch {
      // Left to the renders that follow.
    }
  }

  // Renders the page the document was served with, from its boot data block, against a registry of
  // the served state. The mounted registry is put back afterwards, whether the render finished or
  // raised.
  static #renderServedPage() {
    const mountData = $.#bootMountData();
    const mountedEntries = ComponentRegistry.entries;

    ComponentRegistry.populate(mountData.componentRegistry);

    try {
      return Renderer.renderPage(mountData.pageModule, mountData.pageParams);
    } finally {
      ComponentRegistry.populate(mountedEntries);
    }
  }

  // Fetches a page's own code, which announces itself when it has run (see ScriptRegistry). A
  // bundle that cannot be fetched ends the navigation: see handleScriptFailure.
  static #requestPageBundle(pageModule, pageDigest) {
    LiveReload.recordPageBundleRequest(pageModule, pageDigest);

    ScriptRegistry.request([
      {digest: pageDigest, path: $.#pageBundlePath(pageModule, pageDigest)},
    ]);
  }

  // Hands the data layer the last answers the given snapshot saved (see DataLayer.restoreAnswers).
  // Not into other code or another data model than they were taken with, which a deploy brings: a
  // field can query something else by now, and an answer can name what the model no longer has. The
  // digest of the restored page's bundle is recorded by now, whichever document it was fetched for.
  static #restoreAnswers(pageSnapshot) {
    const fits = LiveReload.snapshotMatches(
      pageSnapshot,
      LiveReload.heldPageDigest(pageSnapshot.pageModule),
      $.#runtimeDigest(),
      $.#dataModelBundleDigest(),
      $.#chunksDigest(),
    );

    Hologram.dataLayer?.restoreAnswers(fits ? pageSnapshot.lazyAnswers : []);
  }

  // The identity period is the one the restored state answers for, which the page keeps.
  static #restorePageSnapshot(pageSnapshot, identityPeriod) {
    const {
      componentRegistryEntries,
      instanceId,
      pageModule,
      pageParams,
      requestedPage,
      scrollPosition,
      subscriptionReceipts,
    } = pageSnapshot;

    // A restore swaps the registry while the previous page is still on screen - the mirror of a
    // forward navigation, where the markup runs ahead instead. The epoch of what the registry
    // answers for was advanced when the restore was decided on; the frame of the mount's first
    // render brings the displayed side level, as that render replaces the previous page's markup.
    ComponentRegistry.populate(componentRegistryEntries);

    // No page has rendered since the tab moved to another user, this one included.
    if (Hologram.dataLayer?.isRenderedForPreviousUser) {
      ComponentRegistry.markForPreviousUser();
    }

    App.instanceId = instanceId;
    App.subscriptionReceiptRegistry.populate(subscriptionReceipts);

    Hologram.#pageModule = pageModule;
    Hologram.#loadingPageModule = null;
    Hologram.#pageParams = pageParams;

    // A snapshot taken before snapshots saved the requested page has none.
    Hologram.#requestedPage = requestedPage ?? null;

    $.pageIdentityPeriod = identityPeriod;
    $.#recordPageUserSeal(identityPeriod);
    $.#recordReceiptsPeriod(identityPeriod);

    $.#scrollPosition = scrollPosition;

    // What a page that never got to mount left behind. The restored state takes its place.
    $.#mountData = null;
    $.#shouldLoadMountData = false;
  }

  // Walks the queue and runs every entry that can run, in order, until the walk is over or the
  // page has to wait. The page waits while the client is mid-transition (the entries belong to the
  // page being moved to, which cannot answer until it mounts), while the page is mounting (its
  // first render has not written the props yet), and while a render is on the stack (the DOM it
  // walks is mid-update, and an action's own render would walk the same tree behind it). A
  // component waits while an action of its own is awaiting, and so do its later entries: a later
  // entry never overtakes an earlier one for the same component. Whoever ends a wait runs the
  // queue again: the settled action, the mount, the finished render.
  //
  // An action stamped with a page that has been left, or whose navigation failed before it could
  // mount, is dropped when the walk reaches it - nothing can answer for it any more. So is an action
  // that was waiting while someone logged in or out: what it reads, the user it acts as and its
  // render would be the new user's. The warning is the trace a button that appears to do nothing
  // leaves behind.
  //
  // One action is no reason to drop the rest: a single focusout flushes every pending slot on the
  // element at once, so a run of several is the ordinary case, and they have nothing to do with one
  // another. Every one is delivered and the first error is raised once the walk is over - the same
  // bargain the debouncer makes with the callbacks it flushes.
  // Deps: [:maps.get/2]
  static #runActions() {
    if ($.#isRunningActions) {
      return;
    }

    $.#isRunningActions = true;

    let firstError;

    try {
      // The components this walk may not run an action for: one whose action is awaiting, and one
      // whose earlier entry was passed over, so that a later entry for it does not overtake it.
      const blockedTargets = new Set($.#awaitingTargets.keys());
      let index = 0;

      while (index < ActionQueue.entries.length) {
        const {action, epoch, actorKeyChanges, isPushed} =
          ActionQueue.entries[index];

        // Dropped whatever the page is doing: a stale entry has nothing to wait for.
        if ($.#hasPageBeenLeft(epoch)) {
          ActionQueue.removeAt(index);

          console.warn(
            "Hologram: dropped an action dispatched on a page that has been left:",
            Interpreter.inspect(
              Erlang_Maps["get/2"](Type.atom("name"), action),
            ),
          );

          continue;
        }

        // And while an action holds the lock: it runs with no other action's code inside it until
        // it stops at Task.await/1 or ends, which runs the queue again (see ActionLock).
        if (
          $.domEpoch !== $.registryEpoch ||
          $.isMounting ||
          $.isRendering ||
          ActionLock.isHeld()
        ) {
          break;
        }

        // Only once no page waits for its mount: until the mount takes in its data, it can't be told
        // whether the page's user is the one the tab took up while its code loaded (see
        // #mountedUserChange). Dropped while its component is blocked, though: it has nothing to
        // wait for then.
        if (!$.#isOfCurrentUser(epoch, actorKeyChanges, isPushed)) {
          ActionQueue.removeAt(index);

          console.warn(
            "Hologram: dropped an action that was waiting to run when the logged-in user changed:",
            Interpreter.inspect(
              Erlang_Maps["get/2"](Type.atom("name"), action),
            ),
          );

          continue;
        }

        // A cid is text by construction, and reading a bitstring's text fills in nothing on it -
        // encoding it as a map key would cache its bytes on the action's own struct.
        const targetKey = Bitstring.toText(
          Erlang_Maps["get/2"](Type.atom("target"), action),
        );

        if (blockedTargets.has(targetKey)) {
          index++;
          continue;
        }

        ActionQueue.removeAt(index);

        let result;

        try {
          result = Hologram.executeAction(action, epoch, actorKeyChanges);
        } catch (error) {
          firstError ??= error;
          continue;
        }

        if (result instanceof Promise) {
          $.#awaitingTargets.set(targetKey, epoch);
          blockedTargets.add(targetKey);

          // Resumed from a microtask rather than from the promise's own continuation, so that an
          // action raising in the resumed run surfaces as an uncaught error, the way every
          // timer-driven action does, and not as the rejection of a promise nobody holds. The
          // promise's own rejection still reaches the "unhandledrejection" listener: finally()
          // passes it through. A microtask and not a timer, so that what waited behind the action
          // runs before the browser paints - a next action with no delay the action put on its own
          // component among them, which the walk its result started passed over while the
          // component was still awaiting.
          result.finally(() => {
            // The page may have been left since, which empties the map, and the destination may
            // be awaiting an action of its own under the same cid - that entry is not this one's.
            if ($.#awaitingTargets.get(targetKey) === epoch) {
              $.#awaitingTargets.delete(targetKey);
            }

            queueMicrotask(() => Hologram.#runActions());
          });
        }
      }
    } finally {
      $.#isRunningActions = false;
    }

    if (firstError !== undefined) {
      throw firstError;
    }
  }

  // The digest of the runtime bundle this document runs, read from the path the asset manifest from
  // the boot data block holds for it.
  static #runtimeDigest() {
    return $.#bundleDigest("hologram/runtime.js");
  }

  // Saves the page on screen under its history entry's id and the URL it stands under. That is the
  // address bar's URL while the page is at it, which app code can have changed without a popstate.
  // Otherwise the address bar shows the URL of the entry the browser went to, which is another
  // page's, and the page is saved under its own (see pageUrl).
  static async #savePageSnapshot(forceSync = false) {
    const pageModule = $.pageModule();

    // The document has neither mounted a page nor restored one yet, while it starts and while the
    // entry's snapshot waits to be restored. There is no state to save, and a save would put one
    // with no page over the entry's snapshot.
    if (pageModule === null) {
      return;
    }

    // The page has no entry to be saved under: the document's own, whose id isn't known (see
    // initHistoryId), until a navigation gives the page on screen one.
    if ($.historyId === null) {
      return;
    }
    $.#refreshPageUrl();

    const pageSnapshot = {
      // The server's numbers the page is showing, which a document loaded later has no other way
      // to get back (see DataLayer.restoreCounts).
      carriedCounts: Hologram.dataLayer?.pageCounts() ?? [],
      // Every chunk the tab has loaded, not only the ones this page's state needs: which of them
      // the state needs is not known here, and a chunk too many costs a restore one cached fetch.
      chunkDigests: Array.from($.#chunkDigests).filter((digest) =>
        ScriptRegistry.isLoaded([digest]),
      ),
      // The digest of every chunk file of the build the document was served from (see
      // Hologram.Assets.ChunkRegistry), so that struct code from another build passes it over.
      chunksDigest: $.#chunksDigest(),
      componentRegistryEntries: ComponentRegistry.entries,
      dataModelBundleDigest: $.#dataModelBundleDigest(),
      // The identity the page's state was produced for. The snapshot is restored only for it: in
      // this document while the period lasts, in another when the tag matches (see
      // #isSnapshotOfCurrentIdentity and isDocumentSnapshotRestorable).
      identityPeriod: $.pageIdentityPeriod,
      identityTag: IdentityTracker.tagFor($.pageIdentityPeriod),
      instanceId: App.instanceId,
      // What the fields reading lazy types last showed, for the page to show again when it is
      // restored (see DataLayer.restoreAnswers).
      lazyAnswers: Hologram.dataLayer?.pageAnswers() ?? [],
      pageDigest: LiveReload.heldPageDigest(pageModule),
      pageModule: pageModule,
      pageParams: Hologram.#pageParams,
      requestedPage: Hologram.#requestedPage,
      runtimeDigest: $.#runtimeDigest(),
      // A restored page is scrolled to its own position in the frame of its first render. Until
      // then the document still holds the left page's.
      scrollPosition: $.#scrollPosition ?? [window.scrollX, window.scrollY],
      subscriptionReceipts: Array.from(
        App.subscriptionReceiptRegistry.entries.entries(),
      ),
      url: $.pageUrl,
    };

    const snapshotKey = $.pageSnapshotKey($.historyId, $.pageUrl);
    const saveNumber = ++$.#snapshotSaveCount;

    // Always save deserialized object to in-memory cache first (fastest)
    $.#pageSnapshots.set(snapshotKey, pageSnapshot);

    const serializedPageSnapshot = Serializer.serialize(pageSnapshot, "client");

    // For beforeunload: save synchronously to session storage only
    if (forceSync) {
      try {
        sessionStorage.setItem(snapshotKey, serializedPageSnapshot);
        $.#unloadSnapshotSaves.set(snapshotKey, saveNumber);
      } catch (error) {
        console.error(
          "Failed to save page snapshot to session storage:",
          error,
        );
      }

      return;
    }

    await $.#queueSnapshotWrite(snapshotKey, () =>
      $.#writePageSnapshot(snapshotKey, serializedPageSnapshot, saveNumber),
    );
  }

  // Writes a snapshot to OPFS, with session storage as the fallback. Never rejects, since the
  // key's next write waits for it.
  static async #writePageSnapshot(
    snapshotKey,
    serializedPageSnapshot,
    saveNumber,
  ) {
    // A save on beforeunload made after this one has put the newer copy in session storage, which
    // stays. The document can live on past beforeunload, when the unload is cancelled or the link
    // was a download, and this write then still finishes.
    const isSessionCopyNewer = () =>
      ($.#unloadSnapshotSaves.get(snapshotKey) ?? 0) > saveNumber;

    try {
      await $.#writeSnapshotFile(snapshotKey, serializedPageSnapshot);

      // Saved to OPFS, so an older copy in session storage goes
      if (!isSessionCopyNewer()) {
        sessionStorage.removeItem(snapshotKey);
        $.#unloadSnapshotSaves.delete(snapshotKey);
      }
    } catch (opfsError) {
      console.error("Failed to save page snapshot to OPFS:", opfsError);

      if (isSessionCopyNewer()) {
        return;
      }

      // Fallback to session storage if OPFS fails
      try {
        sessionStorage.setItem(snapshotKey, serializedPageSnapshot);
        $.#unloadSnapshotSaves.delete(snapshotKey);
      } catch (sessionStorageError) {
        console.error(
          "Failed to save page snapshot to session storage:",
          sessionStorageError,
        );
      }
    }
  }

  // Takes the note an earlier document left when it reloaded for a press found by address (see
  // #reloadEntry): whether this document's load is that reload. The note counts for the next
  // document that starts in the tab, and only when that document was reloaded. Its address isn't
  // checked, since a redirect can load the reload from another one. A note left by a reload that
  // never loaded, as when the visitor stopped it, counts for the next reload, which then isn't
  // checked for a press made before the shell ran.
  static #takeReloadNote() {
    let note;

    try {
      note = sessionStorage.getItem($.#RELOAD_NOTE_KEY);

      if (note !== null) {
        sessionStorage.removeItem($.#RELOAD_NOTE_KEY);
      }
    } catch {
      return false;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    return note !== null && $.#navigationTiming()?.type === "reload";
  }

  // Writes the list of entries the tab left untagged through to session storage (see
  // untaggedEntries).
  static #writeUntaggedEntries() {
    try {
      if ($.untaggedEntries.size === 0) {
        sessionStorage.removeItem($.#UNTAGGED_ENTRIES_KEY);
      } else {
        sessionStorage.setItem(
          $.#UNTAGGED_ENTRIES_KEY,
          JSON.stringify(Object.fromEntries($.untaggedEntries)),
        );
      }

      $.#hasUntaggedEntriesWriteFailed = false;
    } catch (error) {
      $.#hasUntaggedEntriesWriteFailed = true;
      console.error("Failed to save the untagged history entries:", error);
    }
  }

  static async #writeSnapshotFile(snapshotKey, serializedPageSnapshot) {
    const root = await navigator.storage.getDirectory();
    const fileHandle = await root.getFileHandle(snapshotKey, {create: true});
    const writable = await fileHandle.createWritable();
    await writable.write(serializedPageSnapshot);
    await writable.close();
  }
}

const $ = Hologram;
