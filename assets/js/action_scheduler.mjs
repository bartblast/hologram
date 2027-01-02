"use strict";

import ActionQueue from "./action_queue.mjs";
import ActionRunner from "./action_runner.mjs";
import AwaitingActions from "./awaiting_actions.mjs";
import BackForward from "./back_forward.mjs";
import ComponentRegistry from "./component_registry.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import Interpreter from "./interpreter.mjs";
import JsError from "./errors/js_error.mjs";
import JsInterop from "./js_interop.mjs";
import LeftPageStores from "./left_page_stores.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageUser from "./page_user.mjs";
import PendingActions from "./pending_actions.mjs";
import ScriptRegistry from "./script_registry.mjs";
import Type from "./type.mjs";

// Puts actions on the queue (see ActionQueue), at once or later: once a delay has elapsed, or once
// the chunks an action needs have loaded. Each goes on stamped with the page it belongs to and how
// many times the logged-in user had changed, which is what decides later whether it still may run.
export default class ActionScheduler {
  // Made public to make tests easier
  // What JavaScript code dispatched before the runtime could answer for it, in order, each as the
  // arguments of dispatch (see queuePendingJsInterop).
  static pendingJsInteropActions = [];

  // The actions that came from Hologram.dispatchAction (see isFromJsInterop). Kept beside the actions
  // rather than in them, since an action is a term that Elixir code gets, and that is stored with its
  // page's snapshot.
  static #jsInteropActions = new WeakSet();

  // Public API for dispatching actions from JavaScript.
  // Converts plain JS values to Hologram types and schedules the action for execution.
  // Example: globalThis.Hologram.dispatchAction("page", "increment", {amount: 5})
  //
  // The caller can be JS that Elixir code called, which can let an error out to where no catcher can
  // settle it, like in a rejected promise. So the error's report is built before it leaves.
  static dispatch(target, actionName, params) {
    HologramBoxedError.withReport(() => {
      const action = $.#buildJsInteropAction(target, actionName, params);

      // Everything arriving here comes from script the page's own markup carries, so it belongs to
      // the page on screen - which during a transition is not yet the page the registry answers
      // for. The stamp is what lets it wait for that page's mount instead of resolving against the
      // page being left.
      //
      // An error of the runtime is marked as one, so Elixir code can't catch it. What the values above
      // throw while they're converted is about those values, so it isn't.
      JsError.runRuntime(() => $.schedule(action, PageEpochs.domEpoch));
    });
  }

  // Schedules an action a process dispatched, given the process's origin (see erts/process.mjs), for
  // the page the process works for. It only schedules, since the caller is code of a process, during
  // which no action can start (see ActionRunner.run).
  //
  // On the page that is there now, restored or never left, the action runs in a timer of its own, so
  // that the browser can paint between two of them. It has no delay of its own, since a process can
  // sleep before it dispatches one. When the page has been left, the action goes on the list the
  // page's snapshots hold, with no timer, since the restore sets one (see queuePendingActions). With
  // no snapshot the page could be restored from, it's dropped.
  //
  // The process works for the user in its origin, so once the logged-in user changed, the actions it
  // dispatches with that origin are dropped. The count of changes only grows, so that lasts. A page no
  // snapshot could restore can become one that a snapshot can, as when a rollback of a deploy makes the
  // tab hold the page's earlier bundle again. So each action is checked afresh, and only the warning is
  // given once (see ActionRunner.warnLeft).
  //
  // The process is the spawned one whose own code dispatched the action, or null when there is none, as
  // for an action's code and for a callback JavaScript calls. On a left page such a process most likely
  // runs because no link to a component pauses it, which gets a warning of its own when the action is kept
  // (see ActionRunner.warnUnlessLinked). A dropped action has only the warning that says so.
  static dispatchFromProcess(action, origin, process = null) {
    const {actorKeyChanges} = origin;
    const latestEpoch = PageEpochs.latest();

    const epoch = PendingActions.isSamePage(origin.epoch, latestEpoch)
      ? latestEpoch
      : origin.epoch;

    const isLeft = PageEpochs.isLeft(epoch);

    if (!PageUser.isCurrent(origin.epoch, actorKeyChanges, true)) {
      ActionRunner.warnUserChanged(action, origin);
      return;
    }

    if (isLeft && BackForward.restorableSnapshots(epoch).length === 0) {
      ActionRunner.warnLeft(action, origin);
      return;
    }

    if (isLeft && process !== null) {
      ActionRunner.warnUnlessLinked(action, epoch, process);
    }

    PendingActions.add(epoch, action, actorKeyChanges, 0, true, null, origin);

    if (isLeft) {
      $.storeLeftPageAgain(epoch);
    } else {
      $.#setProcessTimer(epoch);
    }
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
  // queue. An action can need that count to be exactly the one of now (see PageUser.isCurrent).
  static enqueue(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
    needsExactCount = false,
  ) {
    ActionQueue.enqueue(action, epoch, actorKeyChanges, needsExactCount);
    ActionRunner.run();
  }

  // Puts an action the mount or a render brings on the queue: at once, or once its delay has
  // elapsed, like any delayed action. The queue is not run here - the mount and the render run it
  // themselves once they are done, and a delayed one enters through schedule's timer, which runs it.
  static enqueueAfterDelay(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
  ) {
    const delay = Type.mapGet(action, Type.atom("delay")) ?? Type.integer(0);

    if (Type.isInteger(delay) && Type.integerToNumber(delay) === 0) {
      ActionQueue.enqueue(action, epoch, actorKeyChanges);
    } else {
      $.schedule(action, epoch, actorKeyChanges);
    }
  }

  // Whether the action came from Hologram.dispatchAction. An action that another document stored with
  // its page is a new term here, so it counts as one that didn't.
  static isFromJsInterop(action) {
    return $.#jsInteropActions.has(action);
  }

  // Queues what the init of the given component put, on the server or on the client: the command and
  // the page first, then the action, or a timer for it when it has a delay. The queue holds them until
  // the render that shows the component is done. They are cleared from the registry's struct, so that
  // neither a later action of the component nor a restored snapshot of the page repeats them.
  // Deps: [:maps.put/3]
  static queueInitResult(cid, componentStruct) {
    const [nextAction, nextCommand, nextPage] = [
      "next_action",
      "next_command",
      "next_page",
    ].map(
      (field) => Type.mapGet(componentStruct, Type.atom(field)) ?? Type.nil(),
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
      // For an action that isn't a map, maps.put/3 raises the badmap error.
      const isTargetMissing =
        !Type.isMap(nextAction) ||
        Type.isNil(Type.mapGet(nextAction, Type.atom("target")) ?? Type.nil());

      const actionWithTarget = isTargetMissing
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
  // An action from a process gets a timer of its own, as on a page that stays, since any number of them
  // can wait, and the browser has to paint between them (see dispatchFromProcess).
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
        ActionRunner.warnUserChanged(entry.action, entry.origin);
      } else if (entry.origin) {
        $.#setProcessTimer(epoch);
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
  // runtime exists, since there is nothing yet to dispatch it to. The mount is the first moment
  // any of it can be answered, so that is where it enters the queue, stamped with the mount's
  // page. A dispatch made once the runtime is up needs no buffer - it carries the epoch of the
  // page that made it and waits on that instead.
  //
  // A dispatch that can't be boxed, like one with a name too long for an atom, is left out. Its
  // error is raised in a task of its own, so that it stops neither the mount nor the dispatches
  // after it.
  static queuePendingJsInterop() {
    const actions = $.pendingJsInteropActions;
    $.pendingJsInteropActions = [];

    actions.forEach(([target, actionName, params]) => {
      let action;

      try {
        action = $.#buildJsInteropAction(target, actionName, params);
      } catch (error) {
        setTimeout(() => {
          throw error;
        });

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
    for (const action of Type.listItems(selfEchoes)) {
      $.enqueueAfterDelay(action, PageEpochs.registryEpoch);
    }
  }

  static queueServerInits() {
    for (const [cid, entry] of Type.mapEntries(ComponentRegistry.entries)) {
      $.queueInitResult(cid, Type.mapGet(entry, Type.atom("struct")));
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
      if (
        !PageUser.isCurrent(epoch, entry.actorKeyChanges, entry.needsExactCount)
      ) {
        PendingActions.remove(epoch, entry);
        ActionRunner.warnUserChanged(entry.action, entry.origin);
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
  // whose user changed during the delay is dropped rather than run as the new one. An action that needs
  // that count to be exactly the one of now, like a pushed one, stays marked as such on the queue.
  static schedule(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
    needsExactCount = false,
    onRun = null,
  ) {
    const delay = $.#delayOf(action);

    if (PageEpochs.isLeft(epoch)) {
      setTimeout(() => {
        $.enqueue(action, epoch, actorKeyChanges, needsExactCount);
      }, delay);

      return;
    }

    const entry = PendingActions.add(
      epoch,
      action,
      actorKeyChanges,
      delay,
      needsExactCount,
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
  // The action goes on the queue marked as needing the exact count: it was sent for the user the tab
  // followed when it arrived, so a mount that takes up another user doesn't keep it the way it keeps
  // what the page's own scripts dispatched (see PageUser.isCurrent).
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
  //
  // The snapshots are stored at most once a second (see LeftPageStores). The actions whose user changed
  // since they were scheduled are dropped at once, though.
  static storeLeftPageAgain(epoch) {
    if ($.#refreshLeftPage(epoch).length > 0) {
      LeftPageStores.request(PendingActions.list(epoch), (forceSync) =>
        // The page can have been restored, or the user can have changed, since the store was asked for.
        BackForward.storeAgain($.#refreshLeftPage(epoch), forceSync),
      );
    }
  }

  // What to tell about a Hologram.dispatchAction call that failed when it looks like one in the order
  // before Hologram 0.14, with the action's name first, or null. Such a call has a component's cid
  // where the action's name goes. Takes the name as JavaScript gave it, and the boxed target.
  static swappedArgumentsHint(actionName, target) {
    // JavaScript can pass anything as the name, or leave it out.
    if (typeof actionName !== "string") {
      return null;
    }

    const cid = Type.bitstring(actionName);

    if (!ComponentRegistry.isCidRegistered(cid)) {
      return null;
    }

    return `The arguments of Hologram.dispatchAction look swapped. Since Hologram 0.14 the target comes first: Hologram.dispatchAction(${Interpreter.inspect(cid)}, ${Interpreter.inspect(target)}, params)`;
  }

  // Takes over what the shim buffered while the runtime was starting (see queuePendingJsInterop).
  static takeOverShim() {
    $.pendingJsInteropActions = globalThis.Hologram._pendingJsInteropActions;
    delete globalThis.Hologram._pendingJsInteropActions;
  }

  // Makes the action of a Hologram.dispatchAction call from its arguments. The default for params is
  // here, since the shim stores undefined for a call without them (see queuePendingJsInterop).
  static #buildJsInteropAction(target, actionName, params = {}) {
    const action = Type.actionStruct({
      name: $.#jsInteropActionName(target, actionName),
      params: JsInterop.boxActionParam(params),
      target: Type.bitstring(target),
    });

    $.#jsInteropActions.add(action);

    return action;
  }

  // The action's delay in milliseconds.
  static #delayOf(action) {
    // The server sends a command's next_action unchecked, so it can be any term.
    if (!Type.isMap(action)) {
      Interpreter.raiseFramelessError(["badmap", action]);
    }

    const delay = Type.mapGet(action, Type.atom("delay")) ?? Type.integer(0);

    return Type.integerToNumber(delay);
  }

  // Puts the next action from a process on the queue, when a timer set for one fired, and runs the
  // queue. It's the first one of the page's list that isn't on the queue yet, rather than the one the
  // timer was set for, which keeps them in the order they were dispatched: the browser can hold back a
  // timer set by a timer, so timers can fire out of order, and a page being restored can get a new
  // action before the ones it waited for have their timers. There is a timer for each action, so none is
  // left behind.
  //
  // The page's list tells whether the page is the latest one, as in #enqueuePending. When it isn't, the
  // action stays on the list, unless no snapshot can bring the page back.
  static #enqueueNextFromProcess(epoch) {
    const latestEpoch = PageEpochs.latest();

    // What the queue still holds under the epoch of a page left won't run from there.
    const queuedEntries = new Set(
      ActionQueue.entries
        .filter((queueEntry) => !PageEpochs.isLeft(queueEntry.epoch))
        .map((queueEntry) => queueEntry.pendingEntry),
    );

    const entry = PendingActions.list(epoch).find(
      (entry) => entry.origin && !queuedEntries.has(entry),
    );

    if (entry === undefined) {
      return;
    }

    if (PendingActions.isSamePage(epoch, latestEpoch)) {
      $.#queuePending(entry, latestEpoch);
      ActionRunner.runForProcess();
    } else {
      ActionRunner.dropUnlessSaved(epoch, entry);
    }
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

  // The atom of the action's name in a Hologram.dispatchAction call. A cid can be longer than an atom,
  // so a call with swapped arguments can fail here already.
  static #jsInteropActionName(target, actionName) {
    try {
      return JsInterop.atomFromName(actionName);
    } catch (error) {
      // JavaScript can pass anything as the target too, and only a string can be boxed as one.
      const hint =
        typeof target === "string"
          ? $.swappedArgumentsHint(actionName, Type.bitstring(target))
          : null;

      if (hint !== null) {
        error.addNote(hint);
      }

      throw error;
    }
  }

  static #queuePending(entry, epoch) {
    ActionQueue.enqueue(
      entry.action,
      epoch,
      entry.actorKeyChanges,
      entry.needsExactCount,
      entry,
    );
  }

  // Readies the page of the given epoch to be stored again while it's away, as before any save (see
  // refreshPendingActions), and returns the snapshots to store. There are none while the page is the
  // latest one, nor when no snapshot in memory can bring it back.
  static #refreshLeftPage(epoch) {
    if (
      !PageEpochs.isLeft(epoch) ||
      PendingActions.isSamePage(epoch, PageEpochs.latest())
    ) {
      return [];
    }

    const pageSnapshots = BackForward.restorableSnapshots(epoch);

    if (pageSnapshots.length > 0) {
      $.refreshPendingActions(epoch);
    }

    return pageSnapshots;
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

  static #setProcessTimer(epoch) {
    setTimeout(() => $.#enqueueNextFromProcess(epoch));
  }

  static #setTimer(entry, epoch, delay) {
    setTimeout(() => $.#enqueuePending(entry, epoch), delay);
  }
}

const $ = ActionScheduler;
