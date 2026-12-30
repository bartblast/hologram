"use strict";

import ActionQueue from "./action_queue.mjs";
import ActionRunner from "./action_runner.mjs";
import AwaitingActions from "./awaiting_actions.mjs";
import BackForward from "./back_forward.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Interpreter from "./interpreter.mjs";
import JsInterop from "./js_interop.mjs";
import MountedPage from "./mounted_page.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageRender from "./page_render.mjs";
import PageUser from "./page_user.mjs";
import PendingActions from "./pending_actions.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Type from "./type.mjs";

// Puts actions on the queue (see ActionQueue), at once or later: once a delay has elapsed, or once
// the chunks an action needs have loaded. Each goes on stamped with the page it belongs to and how
// many times the logged-in user had changed, which is what decides later whether it still may run.
export default class ActionScheduler {
  // Made public to make tests easier
  // What JavaScript code dispatched before the document's first mount, in order: what the shim
  // buffered as the arguments of dispatch, and what dispatch did as an action (see
  // queuePendingJsInterop).
  static pendingJsInteropActions = [];

  // Public API for dispatching actions from JavaScript.
  // Converts plain JS values to Hologram types and schedules the action for execution.
  // Example: globalThis.Hologram.dispatchAction("increment", "page", {amount: 5})
  //
  // Before the document's first mount no page can answer for the action, so it waits in the buffer
  // for that mount. Not on the queue under an epoch: a snapshot the start restores moves the epoch
  // on, and the action would be dropped. When the mount is never going to come, the action goes on,
  // and the queue drops it with a warning. It is converted before it waits, since the script can
  // change the params it passed once this returns.
  static dispatch(actionName, target, params = {}) {
    const action = $.#convertJsInterop(actionName, target, params);

    if (
      MountedPage.module() === null &&
      !PageEpochs.isLeft(PageEpochs.latest())
    ) {
      $.pendingJsInteropActions.push(action);
      return;
    }

    // Everything arriving here comes from script the page's own markup carries, so it belongs to
    // the page on screen - which during a transition is not yet the page the registry answers
    // for. The stamp is what lets it wait for that page's mount instead of resolving against the
    // page being left.
    //
    // Until the document's first render, that is the latest page: a snapshot the start restored has
    // moved the epoch on by then, while the epoch of what is displayed follows only in the frame of
    // that render. The markup on screen is the restored page's own, sent by the server.
    const epoch =
      PageRender.virtualDocument === null
        ? PageEpochs.latest()
        : PageEpochs.domEpoch;

    $.schedule(action, epoch);
  }

  // Forgets what is buffered. The array is replaced, not emptied in place.
  static dropPendingJsInterop() {
    $.pendingJsInteropActions = [];
  }

  // Puts an action on the queue and runs the queue, as for a DOM event's dispatch. A scheduled
  // action goes on it once its timer fires (see schedule). A mount and a render put their own
  // actions on the queue directly, through enqueueAfterDelay, since they run it themselves once
  // they are done. An action carries the epoch of the page it was reasoning about when it was
  // created, and how many times the logged-in user had changed by then, and ActionRunner.run
  // compares both against where the client has got to by the time the action reaches the head of the
  // queue. A pushed action is marked as such (see schedulePushed).
  static enqueue(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
    isPushed = false,
  ) {
    ActionQueue.enqueue(action, epoch, actorKeyChanges, isPushed);
    ActionRunner.run();
  }

  // Puts an action the mount or a render brings on the queue: at once, or once its delay has
  // elapsed, like any delayed action. The queue is not run here - the mount and the render run it
  // themselves once they are done, and a delayed one enters through schedule's timer, which runs it.
  // Deps: [:maps.get/3]
  static enqueueAfterDelay(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
  ) {
    const delay = Erlang_Maps["get/3"](
      Type.atom("delay"),
      action,
      Type.integer(0),
    );

    if (delay.value === 0n) {
      ActionQueue.enqueue(action, epoch, actorKeyChanges);
    } else {
      $.schedule(action, epoch, actorKeyChanges);
    }
  }

  // Drops what is buffered for the document's first mount, each action with the queue's warning, since
  // that mount is never going to come. Called right after the page's epoch is recorded dead, wherever
  // that happens, which is what makes the queue drop them. Does nothing once a page has been mounted,
  // when nothing is buffered.
  //
  // What the queue raises is raised on its own, since the callers have a failed page to recover from:
  // to load the entry afresh, to tell the person, or to raise the error that failed the start.
  // When it is a warning that raises, the actions behind that one stay on the queue, and are dropped
  // the next time it runs.
  static giveUpPendingJsInterop() {
    if ($.pendingJsInteropActions.length === 0) {
      return;
    }

    $.queuePendingJsInterop();

    try {
      ActionRunner.run();
    } catch (error) {
      $.#raiseLater(error);
    }
  }

  // Queues what the init of the given component put, on the server or on the client: the command and
  // the page first, then the action, or a timer for it when it has a delay. The queue holds them until
  // the render that shows the component is done. They are cleared from the registry's struct, so that
  // neither a later action of the component nor a restored snapshot of the page repeats them.
  // Deps: [:maps.get/3, :maps.put/3]
  static queueInitResult(cid, componentStruct) {
    const [nextAction, nextCommand, nextPage] = [
      "next_action",
      "next_command",
      "next_page",
    ].map((field) =>
      Erlang_Maps["get/3"](Type.atom(field), componentStruct, Type.nil()),
    );

    const hasAction = !Type.isNil(nextAction);
    const hasCommandOrPage = !Type.isNil(nextCommand) || !Type.isNil(nextPage);

    if (!hasAction && !hasCommandOrPage) {
      return;
    }

    ComponentRegistry.clearInitResult(cid);

    if (hasCommandOrPage) {
      ActionQueue.enqueueInitResult(
        cid,
        nextCommand,
        nextPage,
        PageEpochs.registryEpoch,
        PageUser.actorKeyChanges(),
      );
    }

    if (hasAction) {
      const target = Erlang_Maps["get/3"](
        Type.atom("target"),
        nextAction,
        Type.nil(),
      );

      const actionWithTarget = Type.isNil(target)
        ? Erlang_Maps["put/3"](Type.atom("target"), cid, nextAction)
        : nextAction;

      $.enqueueAfterDelay(actionWithTarget, PageEpochs.registryEpoch);
    }
  }

  // Takes up the actions a restored page was still waiting for when it was left, the scheduled ones
  // and the ones it still awaits. The delay of a scheduled one kept running while the page was away:
  // an action whose time has passed goes on the queue, in the order they were due, and the others
  // get a timer for what is left. That is never longer than the action's own delay, in case the
  // clock went back. An awaited one is only stamped, as told at the end.
  //
  // The timer set before the page was left can still be running. Whichever of the two comes second
  // finds the action gone from the list (see #enqueuePending and ActionRunner.run).
  //
  // The count of changes of the logged-in user must be exactly the count of now. The queue's own
  // check allows for a change the page's mount made (see PageUser.isCurrent), and the mount it would
  // go by here is the restore's, not the one these actions were scheduled under. An action any user
  // may run has no count, and runs whoever is logged in.
  //
  // For the same reason an action the page still awaits, dispatched under another count, takes one
  // no user has. Its state still lands, as on a page that stays when the user changes, but the
  // command and the action it puts are dropped.
  static queuePendingActions(epoch) {
    const now = Date.now();

    AwaitingActions.stamp(
      AwaitingActions.list(epoch).filter(
        (entry) => entry.actorKeyChanges !== PageUser.actorKeyChanges(),
      ),
      -1,
    );

    const entries = [...PendingActions.list(epoch)].sort(
      (entry1, entry2) => entry1.dueAt - entry2.dueAt,
    );

    for (const entry of entries) {
      if (
        entry.actorKeyChanges !== null &&
        entry.actorKeyChanges !== PageUser.actorKeyChanges()
      ) {
        PendingActions.remove(epoch, entry);
        ActionRunner.warnUserChanged(entry.action);
      } else if (entry.dueAt <= now) {
        $.#queuePending(entry, epoch);
      } else {
        $.#setTimer(
          entry,
          epoch,
          Math.min(entry.dueAt - now, $.#delayOf(entry.action)),
        );
      }
    }
  }

  // A document load leaves a shim that buffers whatever the page's script dispatches before the
  // runtime exists, since there is nothing yet to dispatch it to. The runtime goes on filling that
  // buffer until the document's first mount (see dispatch), which can be long after it started when
  // the page's code is slow or has to be fetched again. The mount is the first moment any of it can
  // be answered, so that is where it enters the queue, stamped with the mount's page. A dispatch
  // made once a page has been mounted needs no buffer - it carries the epoch of the page that made
  // it and waits on that instead. When the mount is never going to come, the buffer enters the queue
  // under the page's dead epoch, to be dropped (see giveUpPendingJsInterop).
  //
  // The shim buffers its arguments as they are, in an array, so they are converted here, and params
  // the script left out get their default. What dispatch buffered is an action already.
  //
  // A shim's action that can't be converted, like one dispatched without a target, is left out, and
  // its error is raised on its own: it must stop neither the other actions nor the mount.
  static queuePendingJsInterop() {
    const actions = $.pendingJsInteropActions;
    $.pendingJsInteropActions = [];

    actions.forEach((entry) => {
      let action;

      try {
        action = Array.isArray(entry) ? $.#convertJsInterop(...entry) : entry;
      } catch (error) {
        $.#raiseLater(error);
        return;
      }

      ActionQueue.enqueue(
        action,
        PageEpochs.registryEpoch,
        PageUser.actorKeyChanges(),
      );
    });
  }

  static queueSelfEchoes(selfEchoes) {
    for (const action of selfEchoes.data) {
      $.enqueueAfterDelay(action, PageEpochs.registryEpoch);
    }
  }

  // Deps: [:maps.get/2]
  static queueServerInits() {
    for (const [cid, entry] of Object.values(ComponentRegistry.entries.data)) {
      $.queueInitResult(cid, Erlang_Maps["get/2"](Type.atom("struct"), entry));
    }
  }

  // Readies the actions the page of the given epoch still waits for, the scheduled ones and the ones
  // it awaits, to be saved with it. The scheduled ones that may not run any more, since the logged-in
  // user changed, are dropped, by the check the queue makes. The others are for the user of now, so
  // they take the count of changes of now: once the page is left, nothing tells any more which
  // changes its mount made (see PageUser.isCurrent), and the count says nothing to another document,
  // which puts its own in place (see PageMount.restorePageState).
  //
  // The actions the page still awaits take the count of now too, when they are for the user of now.
  // The others keep theirs: such an action goes on, and what it puts is dropped once it settles.
  static refreshPendingActions(epoch) {
    const list = PendingActions.list(epoch);

    for (const entry of [...list]) {
      if (!PageUser.isCurrent(epoch, entry.actorKeyChanges, entry.isPushed)) {
        PendingActions.remove(epoch, entry);
        ActionRunner.warnUserChanged(entry.action);
      }
    }

    PendingActions.stamp(list, PageUser.actorKeyChanges());

    AwaitingActions.stamp(
      AwaitingActions.list(epoch).filter((entry) =>
        PageUser.isCurrent(epoch, entry.actorKeyChanges),
      ),
      PageUser.actorKeyChanges(),
    );
  }

  // Runs the action once its delay has elapsed. The timer's callback is a new task, so the browser
  // can paint before the action runs, with no delay too. Until it runs, the action is on the list of
  // what its page waits for, so when the page is left first, the action runs once Back or Forward
  // restores the page (see queuePendingActions), and never on another page.
  //
  // An action of a page that has already been left, like a delayed click on the markup a history
  // restore is about to replace, or whose navigation failed, is not put on any list, and the queue
  // drops it.
  //
  // The stamp is the page the action belongs to, which every caller knows better than this
  // default does: a DOM dispatch passes the displayed page's epoch, a next action its parent's,
  // and a pushed action the page it was sent to (see schedulePushed). The count of changes of the
  // logged-in user is read when the action is scheduled, not when the timer fires, so an action
  // whose user changed during the delay is dropped rather than run as the new one. A pushed action
  // stays marked as such on the queue (see schedulePushed).
  static schedule(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
    isPushed = false,
    onRun = null,
  ) {
    const delay = $.#delayOf(action);

    if (PageEpochs.isLeft(epoch)) {
      setTimeout(() => {
        $.enqueue(action, epoch, actorKeyChanges, isPushed);
      }, delay);

      return;
    }

    const entry = PendingActions.add(
      epoch,
      action,
      actorKeyChanges,
      delay,
      isPushed,
      onRun,
    );

    $.#setTimer(entry, epoch, delay);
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
  // The epoch is the page the action belongs to: a command reply's next action carries the page the
  // command was sent from, and a broadcast - one that came over SSE, or a command reply's self echo
  // - takes the page whose components the registry holds when it arrives, since its target was
  // found among them. So one that arrives while a history restore waits for its page's code belongs
  // to the page being left, even when the restored page holds a component with the same cid. A
  // navigation while the chunks are fetched leaves the action with the page it arrived on. An
  // action whose page has been left by the time it can be scheduled never runs on another page: it
  // waits for its own to be restored (see #schedulePushedLoaded). The count of changes of the
  // logged-in user is read on arrival too - for a command reply after the reply's user has been
  // taken up, so a sign-in's own action runs - and a change of user while the chunks are fetched
  // drops the action, whether its page has been left or not. A broadcast held until a handshake says
  // who the user is comes here only once it has, on the page it arrived on (see
  // Sse.#takeServedUser).
  //
  // The action goes on the queue marked as pushed: it was sent for the user the tab followed when
  // it arrived, so a mount that takes up another user doesn't keep it the way it keeps what the
  // page's own scripts dispatched (see PageUser.isCurrent).
  //
  // A broadcast on a subscription that nobody in particular authorized is for whoever is logged in,
  // so it comes with a null count, and a change of user doesn't drop it. It waits for its own page
  // like any other, though.
  //
  // The first callback, when one is given, is called as the action starts, and never for one dropped.
  // The second is called once the action's chunks are in, right before the action goes on the list of
  // what its page waits for, or on to the queue to be dropped, and never when a chunk fails to load.
  // Deps: [:maps.get/2]
  static schedulePushed(
    action,
    chunkDigests,
    epoch = PageEpochs.componentsEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
    onRun = null,
    onScheduled = null,
  ) {
    PageCode.requestChunks(chunkDigests);

    const scheduleLoaded = () => {
      // First, since the page's snapshots can be stored again below, with what the caller changes.
      onScheduled?.();

      $.#schedulePushedLoaded(action, epoch, actorKeyChanges, onRun);
    };

    if (ScriptRegistry.isLoaded(chunkDigests)) {
      scheduleLoaded();
      return;
    }

    ScriptRegistry.whenLoaded(chunkDigests).then(scheduleLoaded, (digest) => {
      console.warn(
        "Hologram: dropped a pushed action whose chunk failed to load:",
        Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
        digest,
      );
    });
  }

  // Stores the snapshots of the page of the given epoch again, after what it waits for changed while
  // it's away, so that another document finds it as it is now. Does nothing while the page is the
  // latest one, restored or never left, since it's saved when it's left, nor when no snapshot in
  // memory can bring it back.
  static storeLeftPageAgain(epoch) {
    if (
      !PageEpochs.isLeft(epoch) ||
      PendingActions.isSamePage(epoch, PageEpochs.latest())
    ) {
      return;
    }

    const pageSnapshots = BackForward.restorableSnapshots(epoch);

    if (pageSnapshots.length === 0) {
      return;
    }

    // As before any save: it also drops the actions whose user changed since they were scheduled.
    $.refreshPendingActions(epoch);

    BackForward.storeAgain(pageSnapshots);
  }

  // Takes over what the shim buffered while the runtime was starting (see queuePendingJsInterop).
  static takeOverShim() {
    $.pendingJsInteropActions = globalThis.Hologram._pendingJsInteropActions;
    delete globalThis.Hologram._pendingJsInteropActions;
  }

  // The action struct for the arguments of dispatch, which are plain JavaScript values.
  static #convertJsInterop(actionName, target, params = {}) {
    return Type.actionStruct({
      name: Type.atom(actionName),
      params: JsInterop.boxActionParam(params),
      target: Type.bitstring(target),
    });
  }

  // The action's delay in milliseconds.
  // Deps: [:maps.get/3]
  static #delayOf(action) {
    const delay = Erlang_Maps["get/3"](
      Type.atom("delay"),
      action,
      Type.integer(0),
    );

    return Number(delay.value);
  }

  // Runs a pending action whose timer fired, when the page that waits for it is the latest one. The
  // list tells that rather than the epoch it was scheduled under, since a page that was restored
  // since has a new epoch and the same list. An action of a page that is away stays on its list,
  // unless no snapshot can bring the page back, and one that has run or been dropped already isn't
  // on it. The given epoch is the one the timer was set under.
  static #enqueuePending(entry, epoch) {
    const latestEpoch = PageEpochs.latest();

    if (PendingActions.has(latestEpoch, entry)) {
      $.#queuePending(entry, latestEpoch);
      ActionRunner.run();
    } else if (PendingActions.has(epoch, entry)) {
      ActionRunner.dropUnlessSaved(epoch, entry);
    }
  }

  static #queuePending(entry, epoch) {
    ActionQueue.enqueue(
      entry.action,
      epoch,
      entry.actorKeyChanges,
      entry.isPushed,
      entry,
    );
  }

  // Raises the error in a microtask of its own, so that it reaches the error handlers and not the
  // caller.
  static #raiseLater(error) {
    queueMicrotask(() => {
      throw error;
    });
  }

  // Schedules a pushed action whose chunks are in. When its page has been left, the action goes to
  // the page's restore when that is the latest page. Otherwise it goes on the list the page's
  // snapshots hold, with no timer, since the restore sets one (see queuePendingActions). The
  // snapshots are stored again then, so that another document finds the action too. With no snapshot
  // the page could be restored from, nothing can bring it back, and the queue drops the action.
  static #schedulePushedLoaded(action, epoch, actorKeyChanges, onRun) {
    const latestEpoch = PageEpochs.latest();

    if (!PageEpochs.isLeft(epoch)) {
      $.schedule(action, epoch, actorKeyChanges, true, onRun);
      return;
    }

    if (PendingActions.isSamePage(epoch, latestEpoch)) {
      $.schedule(action, latestEpoch, actorKeyChanges, true, onRun);
      return;
    }

    if (BackForward.restorableSnapshots(epoch).length === 0) {
      $.schedule(action, epoch, actorKeyChanges, true);
      return;
    }

    PendingActions.add(
      epoch,
      action,
      actorKeyChanges,
      $.#delayOf(action),
      true,
      onRun,
    );

    // This also drops the action, when the user changed while its chunks loaded.
    $.storeLeftPageAgain(epoch);
  }

  static #setTimer(entry, epoch, delay) {
    setTimeout(() => $.#enqueuePending(entry, epoch), delay);
  }
}

const $ = ActionScheduler;
