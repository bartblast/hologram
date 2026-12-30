"use strict";

import ActionRunner from "./action_runner.mjs";
import BootData from "./boot_data.mjs";
import BootState from "./boot_state.mjs";
import ComponentRegistry from "./component_registry.mjs";
import ElementRefRegistry from "./element_ref_registry.mjs";
import EventListenerRegistry from "./event_listener_registry.mjs";
import EventListeners from "./event_listeners.mjs";
import Hologram from "./hologram.mjs";
import InitialScripts from "./initial_scripts.mjs";
import LiveReload from "./live_reload.mjs";
import MountData from "./mount_data.mjs";
import MountedPage from "./mounted_page.mjs";
import PageFailureNotice from "./page_failure_notice.mjs";
import PageMount from "./page_mount.mjs";
import PageTransition from "./page_transition.mjs";
import PerformanceTimer from "./performance_timer.mjs";
import Renderer from "./renderer.mjs";
import Vdom from "./vdom.mjs";

// Renders the page and patches the document.
export default class PageRender {
  // Whether a render is on the stack - its patch walking the live DOM, or its event bindings
  // being reconciled onto it. Set by render() alone: a patch made outside a render is not
  // covered, and has to keep a dispatch out by its own means.
  static isRendering = false;

  static virtualDocument = null;

  // Patches the document from the virtual document held here to the given one, and keeps the
  // result.
  static patch(newVirtualDocument) {
    $.virtualDocument = Vdom.patchVirtualDocument(
      $.virtualDocument,
      newVirtualDocument,
    );
  }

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
      const isBootRender = $.virtualDocument === null;

      // The page on screen is a render of the state the document was served with. When the page
      // mounted with other state, a snapshot's on a history restore, the mirror is built from a
      // render of the served state, so that it matches what the server sent, and the patch then
      // goes from there to the mounted state's render. Rendered before the page's own render,
      // since each render resets the bindings it collects.
      const servedVirtualDocument =
        isBootRender &&
        !PageMount.isServedStateMounted &&
        BootData.data !== null
          ? $.#renderServedPage()
          : null;

      const newVirtualDocument = Renderer.renderPage(
        MountedPage.module(),
        MountedPage.params(),
      );

      // A page appears either with a navigation's interim patch, which settles focus itself (see
      // PageTransition.show), or with the mount's first render, as after a history restore. The
      // boot render is a mount too, but its page appeared with the document.
      Renderer.isPageArrival =
        PageMount.isMounting && !PageTransition.isPageShown && !isBootRender;
      Renderer.resetFocusCandidates();

      if (isBootRender) {
        $.#mirrorServerPage(newVirtualDocument, servedVirtualDocument);
      }

      $.patch(newVirtualDocument);

      $.#reconcileListeners();

      // A ref names the element this render put under it, which exists only now that the DOM is
      // patched.
      ElementRefRegistry.replace(
        Renderer.resolveRefBindings(),
        MountedPage.module(),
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

      if (BootState.state !== "rendered") {
        BootState.settle("rendered");
      }
    } catch (error) {
      BootState.fail();
      throw error;
    } finally {
      // A template expression is app code and can raise, so the flag is cleared on the way out
      // either way. Leaving it set would silence every dispatch from here on.
      $.isRendering = false;
    }

    console.log("Hologram: page rendered in", PerformanceTimer.diff(startTime));

    // The page works now, whatever failed before. Before the data layer puts up a notice of its own,
    // which stands in the same corner.
    PageFailureNotice.hide();

    // Over the page rather than in it: what the data layer puts in front of the person is its own
    // element, which the patch above leaves alone. Reached only when the render finished, like the
    // queue below.
    Hologram.dataLayer?.rendered();

    // Every component has its props now, and the actions the page starts with run below, so the page
    // is whole. Before they run, since one can navigate, which saves the page.
    PageMount.hasFailed = false;

    // Run after the reconcile above rather than straight after the patch: a waiting action
    // renders, and a render collects the page's <window>/<document> bindings into
    // Renderer.listenerBindings. Running one earlier would leave this render reconciling the
    // other render's bindings.
    //
    // Reached only when the render finished. A render that raised left the DOM and the virtual
    // document describing different pages, and running the queue against that repairs nothing -
    // it waits for the next render that finishes.
    ActionRunner.run();
  }

  // Renders the page for the user the tab moved to, so that an action about to run reads the new
  // user's props (see DataLayer.isRenderedForPreviousUser).
  //
  // A render that raises doesn't stop the action, which may be the one that leaves a page that can't
  // render for the new user, say after a logout (see ActionRunner.#applyResult). A target it
  // didn't finish with has the session user it takes from the context read again (see
  // Renderer.refreshSessionUser). The render the move scheduled raises the same error, unless it
  // stands down for a navigation, and only once the tab is shown when it's hidden.
  static renderForNewUser() {
    try {
      $.render();
    } catch {
      // Left to the renders that follow.
    }
  }

  // On a full document load the old side is built by mirroring a render onto the page the
  // server sent: this render, or the served state's when the page mounted with other state.
  // The patch then adopts those nodes instead of recreating the whole page.
  static #mirrorServerPage(newVirtualDocument, servedVirtualDocument) {
    // Phoenix's live reload iframe and the nodes the runtime renders for the first load only
    // are taken out before the mirror reads the page (see LiveReload.removePhoenixReloader(),
    // BootData.removeBlock() and InitialScripts.remove()). So is the notice that the page's code
    // couldn't be loaded, whose card an element of the page could otherwise take for its own node.
    // When this render raises, the notice is put up again (see PageMount.#failureHandler).
    LiveReload.removePhoenixReloader();
    PageFailureNotice.hide();
    BootData.removeBlock();
    InitialScripts.remove();

    $.virtualDocument = Vdom.mirror(
      servedVirtualDocument ?? newVirtualDocument,
      document.documentElement,
    );
  }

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
  static #reconcileListeners() {
    EventListenerRegistry.reconcile([
      ...Renderer.resolveDragBindings(),
      ...Renderer.resolveListenerBindings(),
      ...Renderer.resolveReachBindings(),
      ...Renderer.resolveResizeBindings(),
    ]);
  }

  // Renders the page the document was served with, from its boot data block, against a registry of
  // the served state. The mounted registry is put back afterwards, whether the render finished or
  // raised, and with it the marks of the components whose props can be the previous user's. The
  // mounted state's render doesn't reach a component that left the page, so only its mark tells an
  // action to read its session user again (see Renderer.refreshSessionUser). What an init/2 puts
  // during this render isn't queued (see Renderer.isServedStateRender).
  static #renderServedPage() {
    const mountData = MountData.fromBootData(BootData.data);
    const mountedEntries = ComponentRegistry.entries;
    const mountedPreviousUserCids = ComponentRegistry.previousUserCids;

    ComponentRegistry.populate(mountData.componentRegistry);
    Renderer.isServedStateRender = true;

    try {
      return Renderer.renderPage(mountData.pageModule, mountData.pageParams);
    } finally {
      Renderer.isServedStateRender = false;
      ComponentRegistry.populate(mountedEntries);
      ComponentRegistry.previousUserCids = mountedPreviousUserCids;
    }
  }
}

const $ = PageRender;
