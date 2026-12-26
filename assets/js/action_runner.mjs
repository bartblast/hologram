"use strict";

import ActionLock from "./action_lock.mjs";
import ActionQueue from "./action_queue.mjs";
import ActionScheduler from "./action_scheduler.mjs";
import Bitstring from "./bitstring.mjs";
import Client from "./client.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Hologram from "./hologram.mjs";
import Interpreter from "./interpreter.mjs";
import Navigation from "./navigation.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageMount from "./page_mount.mjs";
import PageRender from "./page_render.mjs";
import PageSnapshots from "./page_snapshots.mjs";
import PageUser from "./page_user.mjs";
import PendingActions from "./pending_actions.mjs";
import PerformanceTimer from "./performance_timer.mjs";
import Renderer from "./renderer.mjs";
import Type from "./type.mjs";

// Walks the action queue (see ActionQueue), runs the actions on it one at a time (see ActionLock)
// and commits what each one returns: its component's struct, its batch, the render, and the
// command, the action and the page it asks for next.
export default class ActionRunner {
  // Component ids whose action is running asynchronously, each with the epoch of the page it
  // belongs to, from the action's start to the commit of its result. The queue waits for it on
  // that component only: the next action for the component reads its state, and the state it must
  // read is the one the running action is about to write. Other components' actions are not held -
  // an action never writes another component's struct, so there is nothing for them to wait for.
  // Emptied when the page is left: what was awaiting belongs to the page being left, and the
  // destination may hold the same cids.
  static #awaitingTargets = new Map();

  // True while run() walks the queue. A running action can enqueue another one synchronously (an
  // event its own code fires on the DOM, a debounce flush), and that one is picked up by the walk
  // already on the stack rather than by a nested one, which would run it in the middle of its
  // parent.
  static #isRunning = false;

  // The action lock takes the running action's batch out of the slot and puts it back through the
  // data layer, and runs the queue once an action stops at Task.await/1.
  static {
    ActionLock.configure({
      putBatch: (batch) => Hologram.dataLayer?.resumeBatch(batch),
      takeBatch: () => Hologram.dataLayer?.suspendBatch(),
      wake: () => $.run(),
    });
  }

  // Drops a scheduled action of a page that has been left, with the warning, unless a snapshot in
  // memory holds the page's list of pending actions. With no snapshot, as when the page was left
  // before it finished loading, nothing can bring the page back as it was.
  static dropUnlessSaved(epoch, pendingEntry) {
    if (PageSnapshots.holding(PendingActions.list(epoch)).length === 0) {
      PendingActions.remove(epoch, pendingEntry);
      $.#warnLeft(pendingEntry.action);
    }
  }

  // This function is intentionally NOT async. Actions that use Task.await/1 return
  // a Promise, but we handle it with .then() instead of async/await. Making this
  // function async would wrap ALL errors (including from sync actions) in rejected
  // Promises, breaking ChromeDriver/Wallaby error detection which relies on the
  // synchronous "error" event. Async action errors are caught separately via the
  // "unhandledrejection" event listener (see Hologram.#listenForErrors()).
  //
  // Returns the promise of an asynchronous action, settled once its result has been processed - or
  // dropped, when the page it ran on has been left - so that a caller can wait for the commit. A
  // synchronous action returns nothing.
  // TODO: make private (tested implicitely in feature tests)
  // Deps: [:maps.get/2]
  static execute(
    action,
    epoch = PageEpochs.registryEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
  ) {
    // Before the target is looked up: the new user's page may be the one that holds it.
    if (Hologram.dataLayer?.isRenderedForPreviousUser) {
      PageRender.renderForNewUser();
    }

    const startTime = performance.now();
    globalThis.Hologram.isProfilingEnabled = true;

    const name = Erlang_Maps["get/2"](Type.atom("name"), action);
    const params = Erlang_Maps["get/2"](Type.atom("params"), action);
    const target = Erlang_Maps["get/2"](Type.atom("target"), action);

    // getComponentModule() answers with plain null for a cid the registry does not hold, and null
    // reaching callNamedFunction faults on reading a module name off it - a raw TypeError naming
    // neither the cid nor the action, which UncaughtErrors.handle drops because it isn't boxed.
    // An action reaches here only through run(), which runs it when its epoch is the current one
    // and the two epochs agree - so it was created while the registry answered for the page it
    // answers for now. A target that does not resolve is therefore a cid that page never held, not
    // a dispatch that outlived its own page - raised boxed, the way the error overlay reads it.
    if (!ComponentRegistry.isCidRegistered(target)) {
      Interpreter.raiseArgumentError(
        `invalid action target, there is no component with CID: ${Interpreter.inspect(target)}`,
      );
    }

    $.#refreshTarget(target);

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
    // action's code runs inside it (see ActionLock). run() runs an action only while the lock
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
      // the whole of putting them back. The error goes on to UncaughtErrors.handle as it always
      // did.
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
      $.#processResult(
        resultComponentStruct,
        batch,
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

  // Forgets which components are awaiting an action, once their page is left.
  static forgetAwaiting() {
    $.#awaitingTargets.clear();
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
  // render would be the new user's. Not one that any user may run, though. The warning is the trace
  // a button that appears to do nothing leaves behind.
  //
  // A scheduled action is also on its page's list of pending actions (see PendingActions), which it
  // leaves when it runs or is dropped for a change of user. When its page has been left, it only
  // goes off the queue, with no warning: it stays on the list, and runs if the page is restored from
  // its snapshot. It is dropped like the others when no snapshot was saved. One that is gone from
  // the list was put on the queue by another timer too, and has run or been dropped already, so it's
  // passed over.
  //
  // One action is no reason to drop the rest: a single focusout flushes every pending slot on the
  // element at once, so a run of several is the ordinary case, and they have nothing to do with one
  // another. Every one is delivered and the first error is raised once the walk is over - the same
  // bargain the debouncer makes with the callbacks it flushes.
  // Deps: [:maps.get/2]
  static run() {
    if ($.#isRunning) {
      return;
    }

    $.#isRunning = true;

    let firstError;

    try {
      // The components this walk may not run an action for: one whose action is awaiting, and one
      // whose earlier entry was passed over, so that a later entry for it does not overtake it.
      const blockedTargets = new Set($.#awaitingTargets.keys());
      let index = 0;

      while (index < ActionQueue.entries.length) {
        const {action, epoch, actorKeyChanges, isPushed, pendingEntry} =
          ActionQueue.entries[index];

        if (pendingEntry !== null && !PendingActions.has(epoch, pendingEntry)) {
          ActionQueue.removeAt(index);
          continue;
        }

        // Dropped whatever the page is doing: a stale entry has nothing to wait for.
        if (PageEpochs.isLeft(epoch)) {
          ActionQueue.removeAt(index);

          if (pendingEntry === null) {
            $.#warnLeft(action);
          } else {
            $.dropUnlessSaved(epoch, pendingEntry);
          }

          continue;
        }

        // And while an action holds the lock: it runs with no other action's code inside it until
        // it stops at Task.await/1 or ends, which runs the queue again (see ActionLock).
        if (
          !PageEpochs.isSettled() ||
          PageMount.isMounting ||
          PageRender.isRendering ||
          ActionLock.isHeld()
        ) {
          break;
        }

        // Only once no page waits for its mount: until the mount takes in its data, it can't be told
        // whether the page's user is the one the tab took up while its code loaded (see
        // PageUser.isCurrent). Dropped while its component is blocked, though: it has nothing to
        // wait for then.
        if (!PageUser.isCurrent(epoch, actorKeyChanges, isPushed)) {
          ActionQueue.removeAt(index);
          PendingActions.remove(epoch, pendingEntry);
          $.warnUserChanged(action);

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
        PendingActions.remove(epoch, pendingEntry);

        let result;

        try {
          PendingActions.onRun(pendingEntry)?.();

          // An action any user may run acts as the one logged in now. From here on it's that user's,
          // like the next action and the command it brings.
          result = $.execute(
            action,
            epoch,
            actorKeyChanges ?? PageUser.actorKeyChanges(),
          );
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

            queueMicrotask(() => $.run());
          });
        }
      }
    } finally {
      $.#isRunning = false;
    }

    if (firstError !== undefined) {
      throw firstError;
    }
  }

  // Says that an action was dropped because the logged-in user changed since it was dispatched.
  static warnUserChanged(action) {
    $.#warnDropped(
      "dropped an action that was waiting to run when the logged-in user changed:",
      action,
    );
  }

  // The rest of an asynchronous action, once its promise resolved, still holding the lock.
  static #endAsyncAction(
    resolved,
    batch,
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
    if (PageEpochs.isLeft(epoch)) {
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

    $.#processResult(
      resolved,
      batch,
      componentModule,
      name,
      target,
      startTime,
      epoch,
      actorKeyChanges,
    );
  }

  // Deps: [:maps.get/2]
  static #processResult(
    resultComponentStruct,
    batch,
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

      const nextCommand = Erlang_Maps["get/2"](
        Type.atom("next_command"),
        resultComponentStruct,
      );

      if (!Type.isNil(nextCommand)) {
        $.#sendNextCommand(nextCommand, target, epoch, actorKeyChanges);
      }

      $.#saveStruct(target, resultComponentStruct);

      globalThis.Hologram.isProfilingEnabled = false;

      console.log(
        "Hologram: action",
        `:${name.value}`,
        "executed in",
        PerformanceTimer.diff(startTime),
      );

      try {
        PageRender.render();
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
      $.#putNextAction(nextAction, target, epoch, actorKeyChanges);
    }

    if (!Type.isNil(nextPage)) {
      Navigation.goTo(nextPage);
    }

    if (renderError !== undefined) {
      throw renderError;
    }
  }

  // An action with no target goes to the component whose action put it.
  // Deps: [:maps.get/2, :maps.get/3, :maps.put/3]
  static #putNextAction(nextAction, target, epoch, actorKeyChanges) {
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

    // A next action belongs to whatever page its parent belonged to, so it inherits the parent's
    // stamp rather than reading the epoch afresh. That matters when the next action has a delay:
    // its timer can fire after a navigation, and the inherited stamp is what keeps it for its own
    // page instead of landing on a page that never produced it. (A parent that settles after a
    // navigation never gets this far - execute() drops its whole result.) It inherits the parent's
    // count of changes of the logged-in user too, so a parent that was awaiting while someone logged
    // in or out doesn't hand an action to the new user.
    //
    // A next action with no delay runs before the browser paints, so that two components a chain
    // changes are never painted disagreeing. The browser paints between tasks, and a timer would
    // start a new one. The walk that ran a synchronous parent takes the action once the parent is
    // done. An asynchronous parent resolves when no walk is running, and the microtask starts one -
    // a microtask runs before the paint, and an error raised in it is an "error" event, the way a
    // timer-driven action's is, not the rejection of the parent's promise (see the result.finally
    // in run()). After a synchronous parent the microtask's walk finds nothing left to do. A chain
    // with no delay doesn't yield until it ends, so an action that puts itself again with no delay
    // is an infinite loop.
    if (delay.value === 0n) {
      ActionQueue.enqueue(nextAction, epoch, actorKeyChanges);
      queueMicrotask(() => $.run());
    } else {
      ActionScheduler.schedule(nextAction, epoch, actorKeyChanges);
    }
  }

  // Brings what the action reads of its target up to date: the user its session holds, and its
  // derived fields.
  static #refreshTarget(target) {
    // The target left the page, or the render for the new user raised before it finished with the
    // target.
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
        // reason the page can't render (see PageRender.renderForNewUser) or the target left the
        // page. The fields the target holds can be the previous user's, so they go, and an action
        // that reads one raises.
        if (!isTargetForPreviousUser) {
          throw error;
        }

        ComponentRegistry.clearComponentDerived(target);
      }
    }
  }

  // Deps: [:maps.put/3]
  static #saveStruct(target, componentStruct) {
    let savedComponentStruct = Erlang_Maps["put/3"](
      Type.atom("next_action"),
      Type.nil(),
      componentStruct,
    );

    savedComponentStruct = Erlang_Maps["put/3"](
      Type.atom("next_command"),
      Type.nil(),
      savedComponentStruct,
    );

    // Left in, it would navigate again on the component's next action, say after Back restores
    // the page.
    savedComponentStruct = Erlang_Maps["put/3"](
      Type.atom("next_page"),
      Type.nil(),
      savedComponentStruct,
    );

    ComponentRegistry.putComponentStruct(target, savedComponentStruct);
  }

  // Deps: [:maps.get/2, :maps.put/3]
  static #sendNextCommand(nextCommand, target, epoch, actorKeyChanges) {
    if (Type.isNil(Erlang_Maps["get/2"](Type.atom("target"), nextCommand))) {
      nextCommand = Erlang_Maps["put/3"](
        Type.atom("target"),
        target,
        nextCommand,
      );
    }

    // A next command belongs to the page its action belonged to, like a next action does (see
    // #putNextAction), so the action of a reply that lands after that page has been left runs only
    // once Back or Forward restores the page (see ActionScheduler.schedulePushed). An action that
    // was awaiting while someone logged in or out sends none: the server would run it as the new
    // user, with what the action had for the previous one.
    if (PageUser.isCurrent(epoch, actorKeyChanges)) {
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

  // Says why an action was dropped rather than run.
  // Deps: [:maps.get/2]
  static #warnDropped(message, action) {
    console.warn(
      `Hologram: ${message}`,
      Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
    );
  }

  static #warnLeft(action) {
    $.#warnDropped(
      "dropped an action dispatched on a page that has been left:",
      action,
    );
  }
}

const $ = ActionRunner;
