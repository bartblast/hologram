"use strict";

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

  // How long before the document's start the note of a reload for an entry mismatch counts (see
  // listenForPopstate). Long enough for the browser to start the reload, and short enough for a note
  // left behind by a reload that went elsewhere not to meet a later mismatch.
  static #MISMATCH_RELOAD_MAX_AGE_MS = 10_000;

  static #MISMATCH_RELOAD_STORAGE_KEY = "hologram_mismatch_reload";

  static #PAGE_SNAPSHOT_KEY_PREFIX = "hologram_page_snapshot_";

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
  // as its history state.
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

  // True while #runActions walks the queue. A running action can enqueue another one synchronously
  // (an event its own code fires on the DOM, a debounce flush), and that one is picked up by the
  // walk already on the stack rather than by a nested one, which would run it in the middle of its
  // parent.
  static #isRunningActions = false;

  // A navigation's mount data, held between #showNewPage and the mount. The two are not always
  // adjacent: when the destination's code has not loaded yet the mount runs from the bundle's
  // announcement instead, so the state waits here rather than being passed along.
  static #mountData = null;

  static #pageModule = null;
  static #pageParams = null;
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
  // The path and query string this document was rendered for, once the runtime listens for Back
  // and Forward.
  static documentUrl = null;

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

    if (delay.value === 0n) {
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
    globalThis.Hologram.isProfilingEnabled = true;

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
    Hologram.dataLayer?.openBatch(target);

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
      Hologram.dataLayer?.discardBatch();

      throw error;
    }

    if (resultComponentStruct instanceof Promise) {
      return resultComponentStruct.then(
        (resolved) => {
          // The await can span a navigation, and the result belongs to the page the action ran on.
          // Its target may resolve on the destination too - "page", "layout", a cid both pages
          // use - to an instance that never produced it, and when it does not resolve the registry
          // write faults. So the result is dropped whole: the struct, the next command, the render,
          // the next page, as the queue would drop the next action. The synchronous path needs no
          // such check: the queue compared the epoch just before running the action, and nothing
          // can navigate inside a synchronous call. Resolved rather than rejected, so that the
          // queue's finally releases the component and goes on.
          if ($.#hasPageBeenLeft(epoch)) {
            // The action's writes are not the page's: a batch outlives the page that made it, so
            // it is sealed as the action returned rather than dropped with the result.
            Hologram.dataLayer?.closeBatch();

            globalThis.Hologram.isProfilingEnabled = false;

            console.warn(
              "Hologram: dropped the result of an action whose page has been left:",
              Interpreter.inspect(name),
            );

            return;
          }

          Hologram.#processActionResult(
            resolved,
            componentModule,
            name,
            target,
            startTime,
            epoch,
            actorKeyChanges,
          );
        },
        (error) => {
          Hologram.dataLayer?.discardBatch();

          throw error;
        },
      );
    }

    Hologram.#processActionResult(
      resultComponentStruct,
      componentModule,
      name,
      target,
      startTime,
      epoch,
      actorKeyChanges,
    );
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

    // A navigation begun after the click takes over (see executeLoadPrefetchedPageAction).
    if (mapValue.isNavigateConfirmed) {
      Hologram.prefetchedPages.delete(mapKey);

      if ($.navigationCount === mapValue.navigation) {
        Hologram.loadNewPage(mapValue.pagePath, payload);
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
            if (delay.value === 0n) {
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
      module: error.type,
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
    const entry =
      "getEntriesByType" in performance
        ? performance.getEntriesByType("navigation")[0]
        : undefined;

    if (entry !== undefined) {
      return entry.type === "back_forward";
    }

    // Older browsers record it only through the deprecated API.
    return (
      performance.navigation !== undefined &&
      performance.navigation.type === PerformanceNavigation.TYPE_BACK_FORWARD
    );
  }

  // Made public to make tests easier
  //
  // Whether the snapshot of the history entry a new document is loaded for can be restored into
  // it: only when the document was loaded by Back or Forward; only for the identity the server
  // has just rendered the document for, since a snapshot taken for another can hold another
  // user's state; and only into the page and the code it was taken with, as a snapshot that does
  // not fit mounts from the state the server has just rendered instead. The snapshot is the one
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
      LiveReload.snapshotFits(
        pageSnapshot,
        globalThis.Hologram.initialPageDigest,
        $.#runtimeDigest(),
        $.#dataModelBundleDigest(),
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
      return $.#fetchForCurrentIdentity(
        payload,
        pagePath,
        hopCount,
        historyEntryId,
        navigation,
      );
    }

    if (payload.type === "redirect") {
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
      $.historyId = historyEntryId ?? Utils.uuidv7();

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
    for (const [cid, entry] of Object.values(ComponentRegistry.entries.data)) {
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
    for (const action of selfEchoes.data) {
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
    globalThis.Hologram.csrfToken = bootData.csrfToken;
    globalThis.Hologram.identityTag = bootData.identityTag;
    globalThis.Hologram.initialChunkDigests = bootData.chunks;
    globalThis.Hologram.initialPageDigest = bootData.pageDigest;
    globalThis.Hologram.instanceId = bootData.instanceId;
    globalThis.Hologram.replicaId = bootData.replicaId;
    globalThis.Hologram.replicaToken = bootData.replicaToken;

    $.#bootData = bootData;
    $.#serverError = bootData.serverError ?? null;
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
  // Reloads a document a Back or Forward reached before it rendered. The browser records this as a
  // plain reload, which renders the page afresh, and leaving that page would then save it over the
  // entry's snapshot. So the entry is noted for the next document (see wasReloadedForHistoryEntry).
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
      const newVirtualDocument = Renderer.renderPage(
        Hologram.#pageModule,
        Hologram.#pageParams,
      );

      // On a full document load there is no previous render to diff against, only the page the
      // server sent. That page is on screen already, and the browser applied its autofocus, so
      // this render settles no focus.
      const isBootRender = Hologram.virtualDocument === null;

      // A page appears either with a navigation's interim patch, which settles focus itself (see
      // #showNewPage), or with the mount's first render, as after a history restore. The boot
      // render is a mount too, but its page appeared with the document.
      Renderer.isPageArrival = $.isMounting && !$.isPageShown && !isBootRender;
      Renderer.resetFocusCandidates();

      // On a full document load the old side is built by mirroring this render onto the page the
      // server sent. The patch then adopts those nodes instead of recreating the whole page.
      if (isBootRender) {
        // Phoenix's live reload iframe is taken out before the mirror reads the page (see
        // LiveReload.removePhoenixReloader()).
        LiveReload.removePhoenixReloader();

        Hologram.virtualDocument = Vdom.mirror(
          newVirtualDocument,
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
    } finally {
      // A template expression is app code and can raise, so the flag is cleared on the way out
      // either way. Leaving it set would silence every dispatch from here on.
      $.isRendering = false;
    }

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
      (digest) => $.#handleScriptFailure(digest),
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
    Hologram.#onReady(() => $.startDocument(() => Hologram.#init()));
  }

  // Made public to make tests easier
  static async startDocument(init) {
    // Read before the first await: the popstate listener goes up during the init.
    const epoch = Math.max($.domEpoch, $.registryEpoch);

    // An init that answers false is reloading the document.
    if (!Hologram.#isInitiated && (await init()) === false) {
      return;
    }

    const pageSnapshot = $.#documentSnapshot;
    $.#documentSnapshot = null;

    await $.mountDocument(pageSnapshot, epoch);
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

  // Made public to make tests easier
  //
  // Takes over Back and Forward from the listener in the document's inline script, which covers the
  // time before this code has loaded. If the browser moved to another entry in that time, this
  // document is the wrong one for the URL, so it is reloaded instead of booted. Answers whether the
  // boot goes on.
  //
  // A Back that came before the inline script is known only by the tab being on another entry than
  // the one the document was loaded into. A script in the head that pushes an entry on each load
  // looks the same after every reload. So when the document before this one has just reloaded for
  // such a mismatch, this one boots, but only with no entry to go forward to: a push leaves none,
  // while a Back leaves the one it came from. That holds after a popstate the inline script heard
  // too, since a jump to a #fragment the page makes on each load fires one. A popstate that brought
  // the tab back to this document's own entry leaves nothing missed, and there is no reload to note.
  // What is missed is a Forward onto the newest entry, a Back that cancels its reload and a Forward
  // again, all within that time: the document boots under the newest entry.
  static listenForPopstate() {
    const shim = globalThis.Hologram._popstateShim;

    if (shim !== undefined) {
      window.removeEventListener("popstate", shim);
      delete globalThis.Hologram._popstateShim;
    }

    // Read even when nothing was missed, as the note is only for the document right after the
    // reload.
    const wasReloadedForMismatch = $.#wasReloadedForMismatch();

    const isMaybePush =
      globalThis.Hologram._entryMismatch &&
      globalThis.Hologram._missedPopstate &&
      !globalThis.navigation?.canGoForward;

    // Without storage, or with no room in it, nothing would stop the reloads, so a document that
    // can't note its own boots.
    const bootsDespiteMismatch =
      isMaybePush && (wasReloadedForMismatch || !$.#noteMismatchReload());

    if (bootsDespiteMismatch) {
      // The reload was for no Back or Forward, so this document renders the page afresh.
      $.wasReloadedForHistoryEntry();
    } else if (globalThis.Hologram._missedPopstate) {
      // This document never boots, so a further Back only has to reload into its own entry. So
      // does a return from the back/forward cache, when another navigation cancelled the reload.
      window.addEventListener("popstate", () => $.reloadHistoryEntry());

      window.addEventListener("pageshow", (event) => {
        if (event.persisted) {
          $.reloadHistoryEntry();
        }
      });

      $.reloadHistoryEntry();

      return false;
    }

    $.documentUrl = $.#entryUrl();
    window.addEventListener("popstate", Hologram.handlePopstateEvent);

    return true;
  }

  // Made public to make tests easier
  //
  // The document's first mount. A snapshot can need more chunks than the server rendered the page
  // with. It is restored once they are in. When one cannot be had the snapshot is passed over, and
  // the page mounts from the state the server has just rendered, which the document carries.
  static async mountDocument(pageSnapshot, epoch) {
    // A Back or Forward that came in meanwhile decides what the document shows. Restoring this
    // entry's snapshot would put its page under the other entry's URL and history id. Compared by
    // epoch rather than navigation count, since a jump to a #fragment counts as a navigation and
    // leaves this mount to run.
    const isTakenOver = () =>
      $.#popstatesDeciding > 0 ||
      Math.max($.domEpoch, $.registryEpoch) !== epoch;

    // What the mount waits for may be that popstate's by now.
    if (isTakenOver()) {
      return;
    }

    // The document's own page bundle and chunks are what its mount waits for. Their script
    // elements are in the document the server sent, so they are not requested here.
    MountGate.require($.#initialScriptDigests());

    const isRestorable =
      pageSnapshot !== null && (await $.#loadSnapshotChunks(pageSnapshot));

    if (isTakenOver()) {
      return;
    }

    // The snapshot was taken for the identity the document was rendered for, which can have
    // changed while its chunks loaded. Its state would go in under a period that has ended. App code
    // can have changed the URL since the snapshot was found, and it is of the page under the old one.
    if (
      isRestorable &&
      pageSnapshot.url === $.#entryUrl() &&
      IdentityTracker.isCurrent(IdentityTracker.documentPeriod)
    ) {
      $.restoreDocumentSnapshot(pageSnapshot);
    }

    Hologram.#mountWhenReady(false);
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
    }, Number(delay.value));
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

  static #dataModelBundleDigest() {
    return $.#bundleDigest("hologram/data-model.js");
  }

  // Defines the functions of the scripts that announced themselves (see ScriptRegistry), and lets
  // the waiting mount through when they were the last ones it waited for.
  static #defineLoadedScripts() {
    ScriptRegistry.defineLoaded(Hologram.#deps);
    MountGate.settle();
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

  // Deps: [:maps.get/2]
  static #getActionName(action) {
    return Erlang_Maps["get/2"](Type.atom("name"), action).value;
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

    // The URL of the entry the browser went to. Read before anything is awaited, after which the
    // address bar can show another one.
    const entryUrl = $.#entryUrl();

    // The browser has gone back or forward, which takes over from a page still on its way, waiting
    // for its frame or a redirect's hop. Counted before the early returns below too: a Back between
    // #fragments of the page on screen is still what the visitor did last.
    const navigation = $.#beginNavigation();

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
    if (!$.#isNavigationUnderWay()) {
      const takesPageId =
        event.state === null &&
        wasPageAtLocation &&
        window.location.pathname === $.pagePath;

      const staysOnPage = takesPageId || event.state === $.historyId;

      // Those entries can differ in their query string, which the page's first render can depend
      // on. Before that render nothing has handled the change, so the entry is reloaded, and its
      // snapshot restored when it has one.
      if (
        staysOnPage &&
        Hologram.virtualDocument === null &&
        $.documentUrl !== null &&
        entryUrl !== $.documentUrl
      ) {
        $.reloadHistoryEntry();
        return;
      }

      if (takesPageId) {
        history.replaceState($.historyId, null);
        $.#markPageAtLocation();
        return;
      }

      if (event.state === $.historyId) {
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
        event.state === null
          ? null
          : await $.#getPageSnapshot(event.state, entryUrl);

      // The server can be asked only over the socket, which a document that hasn't rendered may not
      // have opened yet, and a failure to ask then reloads the document. If the socket doesn't open
      // in time, that is what happens. A snapshot taken for another identity isn't restored, so
      // nothing is asked for it.
      if (
        pageSnapshot !== null &&
        $.#isSnapshotOfCurrentIdentity(pageSnapshot) &&
        Hologram.virtualDocument === null &&
        $.#isServerAskedForRestore(pageSnapshot) &&
        !Client.isConnected()
      ) {
        await Client.whenConnected(Config.clientFetchTimeoutMs);

        if (isOvertaken()) {
          return;
        }
      }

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
    } catch (error) {
      // The document's first mount stepped aside for this popstate (see mountDocument).
      if (Hologram.virtualDocument === null && popstate === $.#popstateCount) {
        $.reloadHistoryEntry();
      }

      throw error;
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

    // The history id stays the page being left's until the registry holds the page of the entry
    // the browser went to: a snapshot saved meanwhile is of the page still on screen, and belongs
    // under that page's entry. So does the page's URL (see isPageAtLocation).
    const historyEntryId = event.state;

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

    // Every entry the tab has left has a snapshot, saved as it was left, in memory or, for an entry
    // a document before a reload left, in storage. So one with none is an entry whose snapshot
    // could not be read back, or one that app code made or put under another URL, for which the
    // page was not saved. Nothing else describes its page, and the state the document was
    // loaded with belongs to whichever page and user the tab started out with, so the browser
    // loads the entry afresh.
    if (pageSnapshot === null) {
      Hologram.reloadBrowserLocation();
      return;
    }

    const pageModule = pageSnapshot.pageModule;

    // A mount still waiting belongs to a navigation this one supersedes, and nothing is put in its
    // place until the snapshot's chunks are in.
    MountGate.cancel();
    MountGate.require([]);

    // Asked for now, so that they load while the server is asked for the page's bundle.
    const snapshotChunksLoaded = $.#loadSnapshotChunks(pageSnapshot);

    // Closes the transition. A snapshot is restored only once its chunks are in, so that one that
    // cannot be restored leaves the tab as it was, and the entry's page is asked for instead.
    const mount = async (isPageModuleRegistered, pageBundleDigests) => {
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

    if ($.#isPageModuleRegistered(pageModule)) {
      MountGate.require([]);

      return mount(true, []);
    }

    try {
      await Client.fetchPageDigest(
        pageModule,
        (pageDigest) => {
          // The scripts required and the mount waiting are the later navigation's by now.
          if (isSuperseded()) {
            return null;
          }

          LiveReload.recordPageBundle(pageModule, pageDigest);

          MountGate.require([pageDigest]);
          $.#requestPageBundle(pageModule, pageDigest);

          return mount(false, [pageDigest]);
        },
        (_resp) => {
          // This popstate cancelled the first mount, so a document that hasn't rendered would stay
          // unmounted.
          if (Hologram.virtualDocument === null) {
            if (!isSuperseded()) {
              $.reloadHistoryEntry();
            }

            return;
          }

          // The mount that would have closed this transition is never going to run.
          $.deadEpochs.add(epoch);

          throw new HologramRuntimeError(
            "Failed to fetch page bundle path for: " +
              Interpreter.inspect(pageModule),
          );
        },
      );
    } catch (error) {
      // The failure callback above dealt with it: the request rejects as well.
      if (Hologram.virtualDocument !== null) {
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

  // A page bundle or a chunk could not be fetched. When the mount waits for it, the mount is never
  // going to run, so the epoch is recorded dead: what belongs to it is dropped rather than held
  // (see #runActions). A script no longer required belongs to a navigation a later one superseded,
  // and its failure says nothing about the one now in flight.
  //
  // Answers whether the failure is one the tab is prepared for, which is what keeps it from being
  // raised (see ScriptRegistry.request()): a chunk that only a snapshot restore waits for, which
  // goes on without the snapshot when it cannot have it.
  static #handleScriptFailure(digest) {
    if (MountGate.requires(digest)) {
      MountGate.cancel();

      // A popstate cancelled the first mount for this script, so a document that hasn't rendered
      // would stay unmounted. Its own scripts never come through here, so this can't reload forever.
      if (Hologram.virtualDocument === null) {
        $.reloadHistoryEntry();
        return true;
      }

      $.deadEpochs.add(Math.max($.domEpoch, $.registryEpoch));

      return false;
    }

    return Array.from($.#restoresInFlight).some((digests) =>
      digests.includes(digest),
    );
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

    if (!$.listenForPopstate()) {
      return false;
    }

    // The page is being left, for good or into the browser's back/forward cache.
    window.addEventListener("pagehide", () => {
      Sse.suspend();
      IdentityBroadcast.suspend();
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

    // The identity the server rendered the document for, which the responses that follow are
    // compared with.
    IdentityTracker.init(globalThis.Hologram.identityTag);

    // Recorded before anything else is awaited: a jump to a #fragment can come at any point from
    // here on, and the data model awaited above comes before the handlers that read this. Neither
    // branch below changes the URL, and a snapshot is restored at boot only while the address bar
    // shows the URL it was taken for (see mountDocument).
    $.pagePath = window.location.pathname;
    $.#markPageAtLocation();
    $.listenForEntryChange();

    // The entry carries an id when the tab has been on it before: gone back or forward to,
    // reloaded, or, in Chrome, loaded again under the same URL. Its snapshot is restored only for
    // Back and Forward (see isDocumentSnapshotRestorable), which includes the reload a document
    // makes for a Back or Forward that reached it before it rendered.
    const isHistoryReload = $.wasReloadedForHistoryEntry();

    if (history.state) {
      $.historyId = history.state;
      const pageSnapshot = await $.#getPageSnapshot(
        history.state,
        $.#entryUrl(),
      );

      if (
        $.isDocumentSnapshotRestorable(
          pageSnapshot,
          isHistoryReload || $.isBackForwardLoad(),
        )
      ) {
        $.#documentSnapshot = pageSnapshot;
      }
    } else {
      $.historyId = Utils.uuidv7();

      // Only tags the entry with its id. Given no URL, the browser keeps the one the user opened,
      // query string and fragment included.
      history.replaceState($.historyId, null);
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

    ScriptRegistry.markRequested($.#initialScriptDigests());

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
    return Array.from(element.attributes).every(({name, value}) => {
      const text = `${name} ${value}`.toLowerCase();
      return !text.includes("<script") && !text.includes("<style");
    });
  }

  static #isPageModuleRegistered(pageModule) {
    return $.#registeredPageModules.has(pageModule.value);
  }

  static #isPrefetchPageTimedOut(mapKey) {
    return (
      Date.now() - Hologram.prefetchedPages.get(mapKey).timestamp >
      Config.fetchPageTimeoutMs
    );
  }

  // Whether restoring the snapshot takes asking the server for its page's bundle: to load it, or,
  // where live reload runs, to tell whether the snapshot is outdated (see #isSnapshotOutdated).
  static #isServerAskedForRestore(pageSnapshot) {
    return (
      globalThis.Hologram.config.liveReload ||
      !$.#isPageModuleRegistered(pageSnapshot.pageModule)
    );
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

    if (
      pageSnapshot.pageModule.value !== pageModule.value ||
      pageSnapshot.requestedPage?.pageModule.value !==
        requestedPage?.pageModule.value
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
  // page's current one, or the tab holds the page's code in an older version: either way, the
  // page is loaded afresh instead. Asks the server which bundle serves the page now, which is worth
  // a round trip only where live reload runs; if no answer comes, the snapshot is restored as it
  // always was.
  //
  // An error page's snapshot is always outdated where live reload runs. The page it stands in for
  // decided to deny the request, and the snapshot doesn't hold which code of that page decided, so
  // the requested page is asked for again, which also runs its middleware with its current code.
  static async #isSnapshotOutdated(pageSnapshot) {
    if (!globalThis.Hologram.config.liveReload) {
      return false;
    }

    if (pageSnapshot.requestedPage) {
      return true;
    }

    let currentPageDigest;

    try {
      currentPageDigest = await Client.fetchPageDigest(pageSnapshot.pageModule);
    } catch {
      return false;
    }

    return (
      !LiveReload.snapshotFits(
        pageSnapshot,
        currentPageDigest,
        $.#runtimeDigest(),
        $.#dataModelBundleDigest(),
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
            ? null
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
    Hologram.#pageParams = mountData.pageParams;
    Hologram.#requestedPage = mountData.requestedPage;

    $.pageIdentityPeriod = mountData.identityPeriod ?? null;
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
      mountData = Hologram.#loadMountData(isPageModuleRegistered);
    } else {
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

    // What arrived during the transition waits behind the mount's own actions, so that a page
    // starts the same way however it was reached: on a document load the page's script dispatches
    // into the shim's buffer, which is enqueued below, after the server inits' actions.
    const waitingEntries = ActionQueue.drain();

    Hologram.queueActionsFromServerInits();

    if (mountData) {
      Hologram.queueSelfEchoes(mountData.selfEchoes);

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
        isTakenOver() ? null : Hologram.loadNewPage(pagePath, payload),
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

        if (error instanceof HologramBoxedError) {
          error.name = error.type;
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

  // Notes for the next document that this one reloads for an entry mismatch. Answers whether it
  // could.
  static #noteMismatchReload() {
    try {
      sessionStorage.setItem($.#MISMATCH_RELOAD_STORAGE_KEY, Date.now());

      return true;
    } catch {
      return false;
    }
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
          ? null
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
  static #processActionResult(
    resultComponentStruct,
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
      Hologram.dataLayer?.discardBatch();

      throw error;
    }

    // Sealed BEFORE the render below, so the one frame that follows shows the action's state
    // change and its data change together - which is the whole point of the batch boundary being
    // the action.
    Hologram.dataLayer?.closeBatch();

    let nextAction = Erlang_Maps["get/2"](
      Type.atom("next_action"),
      resultComponentStruct,
    );

    const nextPage = Erlang_Maps["get/2"](
      Type.atom("next_page"),
      resultComponentStruct,
    );

    let nextCommand = Erlang_Maps["get/2"](
      Type.atom("next_command"),
      resultComponentStruct,
    );

    if (!Type.isNil(nextCommand)) {
      if (Type.isNil(Erlang_Maps["get/2"](Type.atom("target"), nextCommand))) {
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

    ComponentRegistry.putComponentStruct(target, savedComponentStruct);

    globalThis.Hologram.isProfilingEnabled = false;

    console.log(
      "Hologram: action",
      `:${name.value}`,
      "executed in",
      PerformanceTimer.diff(startTime),
    );

    let renderError;

    try {
      Hologram.render();
    } catch (error) {
      if (!Hologram.dataLayer?.isRenderedForPreviousUser) {
        throw error;
      }

      // The page can't render for the user the tab moved to, say after a logout, and this action may
      // be the one that leaves it. So what it asks for next is done before the error is raised.
      renderError = error;
    }

    // After the render rather than before it: what the user sees does not wait on the network.
    Hologram.dataLayer?.flush();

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
      if (delay.value === 0n) {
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

  static #registerPageModule(pageModule) {
    $.#registeredPageModules.add(pageModule.value);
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

  // Fetches a page's own code, which announces itself when it has run (see ScriptRegistry). A
  // bundle that cannot be fetched ends the navigation: see #handleScriptFailure.
  static #requestPageBundle(pageModule, pageDigest) {
    ScriptRegistry.request(
      [{digest: pageDigest, path: $.#pageBundlePath(pageModule, pageDigest)}],
      (digest) => $.#handleScriptFailure(digest),
    );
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
    Hologram.#pageParams = pageParams;

    // A snapshot taken before snapshots saved the requested page has none.
    Hologram.#requestedPage = requestedPage ?? null;

    $.pageIdentityPeriod = identityPeriod;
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

        if ($.domEpoch !== $.registryEpoch || $.isMounting || $.isRendering) {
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

  // Whether the document before this one has just reloaded for an entry mismatch (see
  // listenForPopstate). Answers once.
  static #wasReloadedForMismatch() {
    try {
      const reloadedAt = sessionStorage.getItem($.#MISMATCH_RELOAD_STORAGE_KEY);

      sessionStorage.removeItem($.#MISMATCH_RELOAD_STORAGE_KEY);

      // Up to the document's start, so that one that is slow to load still counts the note. It would
      // reload forever otherwise. Not performance.timeOrigin, which the browser can take from a clock
      // that drifts from this one.
      const startedAt = Date.now() - performance.now();

      return startedAt - Number(reloadedAt) < $.#MISMATCH_RELOAD_MAX_AGE_MS;
    } catch {
      return false;
    }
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

  static async #writeSnapshotFile(snapshotKey, serializedPageSnapshot) {
    const root = await navigator.storage.getDirectory();
    const fileHandle = await root.getFileHandle(snapshotKey, {create: true});
    const writable = await fileHandle.createWritable();
    await writable.write(serializedPageSnapshot);
    await writable.close();
  }
}

const $ = Hologram;
