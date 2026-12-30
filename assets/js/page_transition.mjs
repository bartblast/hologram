"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import Client from "./client.mjs";
import Debouncer from "./debouncer.mjs";
import Deserializer from "./deserializer.mjs";
import ElementRefRegistry from "./element_ref_registry.mjs";
import EventListenerRegistry from "./event_listener_registry.mjs";
import MountData from "./mount_data.mjs";
import MountGate from "./mount_gate.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageFailureNotice from "./page_failure_notice.mjs";
import PageMount from "./page_mount.mjs";
import PageRender from "./page_render.mjs";
import PageUser from "./page_user.mjs";
import Renderer from "./renderer.mjs";
import ServerErrorOverlay from "./server_error_overlay.mjs";
import Throttler from "./throttler.mjs";

// Takes the page being left down and puts the next one on screen before its code is in.
export default class PageTransition {
  // Whether a navigation has put its page on screen under the page's own entry while the registry
  // still holds the page it was left from. Set by show and cleared by end, when the registry takes a
  // page. A history restore waiting for its page leaves it alone: the page being left stays on
  // screen under its own entry until the restore. A restore that raises sets it too, since the
  // registry can hold parts of both pages then.
  static isPageOnItsWay = false;

  // Whether the destination of the navigation in progress is on screen already, put there by the
  // interim patch in show. That patch is where the page appears, so it is where focus is settled,
  // and the mount's render then has nothing of the kind to do. A history restore has no interim
  // patch - the left page stays up until the mount's render - so there the mount's render is where
  // the page appears. Cleared when a navigation starts and when a mount's render is done.
  static isPageShown = false;

  // The module of the page a navigation in flight is to mount, which hasn't mounted or been
  // restored since, or null.
  static loadingPageModule = null;

  // Names the page a navigation or a history restore is to mount.
  static beginLoading(pageModule) {
    $.loadingPageModule = pageModule;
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
  static disarmLeftPage() {
    Debouncer.cancelAll();
    Throttler.cancelAll();
    EventListenerRegistry.detachAll();
    ElementRefRegistry.clear();

    // A page left before it mounted never showed its exception.
    MountData.holdServerError(null);

    // What it says is about the page being left.
    PageFailureNotice.reset();

    // Nothing of the destination is on screen yet, whichever way it arrives.
    $.isPageShown = false;
  }

  // Ends the transition: the registry has taken a page.
  static end() {
    $.loadingPageModule = null;
    $.isPageOnItsWay = false;
  }

  // Ends the page's arrival: the mount's render is done.
  static endArrival() {
    $.isPageShown = false;
  }

  // Gives up a page that raised while show was putting it on screen, and tells the person. A mount
  // still waiting is an earlier navigation's, which this one took over from. The epoch is
  // recorded dead, so that what belongs to the page is dropped rather than held, unless it was the
  // mount itself that raised: the registry answers for the page then.
  static fail() {
    MountGate.cancel();

    if (!PageEpochs.isSettled()) {
      PageEpochs.markDead(PageEpochs.latest());
      ActionScheduler.giveUpPendingJsInterop();
    }

    PageFailureNotice.show();
  }

  // Puts the page the server described on screen, before any of that page's own code has arrived.
  //
  // The payload carries the render the server performed, so patching it into the document shows
  // the page a round trip after it was asked for, rather than a round trip plus a bundle plus a
  // render. What the patch puts on screen is inert - the tree carries no event bindings - until
  // the mount at the end renders the page for itself and adopts these nodes, which is what the keys
  // both renders agree on are for.
  //
  // The scripts the server would have served with the page ride in the tree and are patched in
  // with everything else, so they run here, the same way they run when the browser loads a
  // document. The mount data isn't among them: it comes beside the tree, as payload fields. The
  // page's own bundle is the exception, taken out by #dropPageBundleScript.
  //
  // A page this client has already run needs no bundle at all, so it mounts as soon as the patch
  // is done. Otherwise the bundle is fetched, and running it announces the page is ready to
  // mount.
  static show(payload) {
    // What an earlier page buffered and never got to dispatch belongs to that page, and that
    // page is being left too. The buffer predates stamping - a document load fills it before the
    // runtime exists - so it is the one queue the epoch cannot speak for, and it is emptied by
    // hand.
    ActionScheduler.dropPendingJsInterop();

    // This line is the last instant that is still only the page being left - nothing of the
    // destination is on screen, none of its listeners are attached, none of its scripts have run
    // - so everything armed here provably belongs to the page being left.
    $.disarmLeftPage();

    // The patch below puts the destination's markup on screen and runs its scripts, so the epoch
    // of what is displayed advances here, ahead of the registry - the mount brings the registry
    // level. What the destination's script dispatches from here on carries that epoch and waits
    // for the mount, while everything armed before this line belongs to the page being left.
    PageEpochs.beginOnScreen();

    // Right after the epoch, so that when anything below raises, the page left, which the registry
    // still holds, isn't saved under the new page's entry (see BackForward.savePageSnapshot).
    $.isPageOnItsWay = true;

    PageUser.noteMountEpochStart(PageEpochs.domEpoch);
    Client.abortBinding();

    const pageModule = Deserializer.deserialize(payload.pageModule);
    const isPageModuleRegistered = PageCode.isPageModuleRegistered(pageModule);

    // Whether or not the tab holds the page's code, a live reload of it before the mount reloads
    // the tab (see LiveReload.handleReload()).
    $.beginLoading(pageModule);

    $.#requireCode(payload, pageModule, isPageModuleRegistered);

    MountData.expectPage();

    // Readable before the patch, rather than as a side effect of a script the patch inserts and
    // the browser then runs.
    MountData.hold(MountData.fromPayload(payload, pageModule));

    MountData.holdServerError(payload.serverError ?? null);

    $.#patchIn(payload, pageModule);

    // A page whose code the tab holds mounts now. The mount of any other waits for its bundle to
    // announce itself.
    PageMount.mountWhenReady(isPageModuleRegistered);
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
    const key = `__hologramScript__:${PageCode.pageBundlePath(pageModule, pageDigest)}`;

    const headVnode = virtualDocument.children.find(
      (childVnode) => childVnode?.sel === "head",
    );

    if (headVnode) {
      headVnode.children = headVnode.children.filter(
        (childVnode) => childVnode?.key !== key,
      );
    }
  }

  // Puts the page's markup on screen.
  static #patchIn(payload, pageModule) {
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

    PageRender.patch(newVirtualDocument);

    Renderer.settleFocus(false);
    $.isPageShown = true;
  }

  // Asks for the code the page needs and has the mount wait for it.
  static #requireCode(payload, pageModule, isPageModuleRegistered) {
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
      PageCode.requestPageBundle(pageModule, payload.pageDigest);
    }

    PageCode.requestChunks(chunkDigests);
  }
}

const $ = PageTransition;
