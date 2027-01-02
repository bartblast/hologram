"use strict";

import ActionQueue from "./action_queue.mjs";
import ActionScheduler from "./action_scheduler.mjs";
import AwaitingActions from "./awaiting_actions.mjs";
import BackForward from "./back_forward.mjs";
import Bitstring from "./bitstring.mjs";
import CallStack from "./erts/call_stack.mjs";
import Client from "./client.mjs";
import ComponentProcesses from "./component_processes.mjs";
import ComponentRegistry from "./component_registry.mjs";
import ERTS from "./erts.mjs";
import Hologram from "./hologram.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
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

// Walks the action queue (see ActionQueue), runs each action on it in its component's process (see
// ComponentProcesses) and commits what each one returns: its component's struct, its batch, the render,
// and the command, the action and the page it asks for next.
export default class ActionRunner {
  // How many results have been held so far, which numbers them in the order they settled (see
  // #heldResults).
  static #heldResultCount = 0;

  // The results of asynchronous actions that settled once their page had been left, each as the
  // function that applies it and its number, by the action's entry on its page's awaiting list (see
  // AwaitingActions). Kept beside the entry rather than on it, since the entry gets serialized with
  // its page's snapshot. A result waits here until run() finds its page back on screen.
  static #heldResults = new WeakMap();

  // True while run() walks the queue. A running action can enqueue another one synchronously (an
  // event its own code fires on the DOM, a debounce flush), and that one is picked up by the walk
  // already on the stack rather than by a nested one, which would run it in the middle of its
  // parent.
  static #isRunning = false;

  // Whether an action from a process ran since the last timer that lets one run (see
  // runForProcess).
  static #hasRunFromProcess = false;

  // Whether a timer is set for the actions from processes that a walk skipped (see
  // #setProcessTimer).
  static #isProcessTimerSet = false;

  // The origins of the processes that were told that their actions get dropped (see #warnDropped).
  static #warnedOrigins = new WeakSet();

  // The processes that were told that no link to a component pauses them (see warnUnlessLinked).
  static #warnedProcesses = new WeakSet();

  // Drops a scheduled action of a page that has been left, with the warning, unless a snapshot in
  // memory holds the page's list of pending actions. With no snapshot, as when the page was left
  // before it finished loading, nothing can bring the page back as it was.
  static dropUnlessSaved(epoch, pendingEntry) {
    if (PageSnapshots.holding(PendingActions.list(epoch)).length === 0) {
      PendingActions.remove(epoch, pendingEntry);
      $.warnLeft(pendingEntry.action, pendingEntry.origin);
    }
  }

  // This function is intentionally NOT async. An action that waits, like at Task.await/1, gives
  // a Promise, but we handle it with .then() instead of async/await. Making this
  // function async would wrap ALL errors (including from sync actions) in rejected
  // Promises, breaking ChromeDriver/Wallaby error detection which relies on the
  // synchronous "error" event. Async action errors are caught separately via the
  // "unhandledrejection" event listener (see Hologram.#listenForErrors()).
  //
  // Returns the promise of an asynchronous action, settled once its result has been processed, so
  // that a caller can wait for the commit. When the page it ran on has been left, it settles once the
  // result is held for the page's restore, or dropped when nothing can bring the page back. A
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

    const name = Erlang_Maps["get/2"](Type.atom("name"), action);
    const params = Erlang_Maps["get/2"](Type.atom("params"), action);
    const target = Erlang_Maps["get/2"](Type.atom("target"), action);

    // Worked out before the action runs, since another page's components can be in the registry by the
    // time an action that waits fails.
    const hint = $.#swappedArgumentsHint(action);

    // getComponentModule() answers with plain null for a cid the registry does not hold, and null
    // reaching callNamedFunction faults on reading a module name off it - a raw TypeError naming
    // neither the cid nor the action, which UncaughtErrors.handle drops because it isn't boxed.
    // An action reaches here only through run(), which runs it when its epoch is the current one
    // and the two epochs agree - so it was created while the registry answered for the page it
    // answers for now. A target that does not resolve is therefore a cid that page never held, not
    // a dispatch that outlived its own page - raised boxed, the way the error overlay reads it.
    if (!ComponentRegistry.isCidRegistered(target)) {
      const message = `invalid action target, there is no component with CID: ${Interpreter.inspect(target)}`;

      Interpreter.raiseArgumentError(
        hint === null ? message : `${message}. ${hint}`,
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

    let resultComponentStruct;

    try {
      resultComponentStruct = $.#callAction(
        componentModule,
        args,
        context,
        batch,
        target,
        epoch,
      );
    } catch (error) {
      // Nothing half-done: an action that raises leaves no rows behind, and dropping the batch is
      // the whole of putting them back. The error goes on to UncaughtErrors.handle as it always
      // did.
      Hologram.dataLayer?.discardBatch(batch);

      $.#addSwappedArgumentsHint(error, name, hint);

      throw error;
    }

    if (resultComponentStruct instanceof Promise) {
      return resultComponentStruct.then(
        (resolved) =>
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
          ),
        (error) => {
          Hologram.dataLayer?.discardBatch(batch);
          $.#addSwappedArgumentsHint(error, name, hint);

          throw error;
        },
      );
    }

    $.#sealResult(resultComponentStruct, batch, componentModule, name);

    $.#applyResult(
      resultComponentStruct,
      componentStruct,
      name,
      target,
      startTime,
      epoch,
      actorKeyChanges,
    );
  }

  // Walks the queue and runs every entry that can run, in order, until the walk is over or the
  // page has to wait. The page waits while the client is mid-transition (the entries belong to the
  // page being moved to, which cannot answer until it mounts), while the page is mounting (its
  // first render has not written the props yet), and while a render is on the stack (the DOM it
  // walks is mid-update, and an action's own render would walk the same tree behind it). A
  // component waits while an action of its own is awaiting (see AwaitingActions), since its next
  // action reads the state the awaiting one is about to write. So do its later entries: a later
  // entry never overtakes an earlier one for the same component. Other components' actions are not
  // held - an action never writes another component's struct, so there is nothing for them to wait
  // for. Whoever ends a wait runs the queue again: the settled action, the mount, the finished
  // render.
  //
  // The results held for the page (see #endAsyncAction) are applied first, so that what waits for
  // their components runs on the state they bring.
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
  // An action that has to wait for its component goes on that list too, as a scheduled action that is
  // due, so that it isn't lost when its page is left meanwhile.
  //
  // After an action from a process, no walk runs another one until a timer allows it (see
  // runForProcess), so that the browser can paint between them. Several can be on the queue at once,
  // after a wait for the page or for their component. The ones left for later don't hold back the other
  // actions of their component, like a click, or the next action the one that ran put.
  //
  // The command and the page a component's init put wait on the queue as an entry of their own (see
  // ActionScheduler.queueInitResult), and are dropped for the same reasons as an action. They run no
  // code of the component, so they don't wait for its awaiting action.
  //
  // One action is no reason to drop the rest: a single focusout flushes every pending slot on the
  // element at once, so a run of several is the ordinary case, and they have nothing to do with one
  // another. Every one is delivered and the first error is raised once the walk is over - the same
  // bargain the debouncer makes with the callbacks it flushes.
  //
  // Nothing runs while the scheduler is busy: inside a spawned process or an action that resumed, whose
  // code can get here too, e.g. by firing an event on the DOM, or during any other call of compiled code
  // from JS. No process can be started there. So the walk waits until that code is done, and so do the
  // held results. The microtask comes after it, so it finds the scheduler free.
  // Deps: [:maps.get/2]
  static run() {
    if ($.#isRunning) {
      return;
    }

    if (ERTS.scheduler?.isBusy()) {
      queueMicrotask(() => $.run());
      return;
    }

    $.#isRunning = true;

    let firstError;

    try {
      firstError = $.#applyHeldResults();

      // The components this walk may not run an action for: one whose action is awaiting, and one
      // whose earlier entry was passed over, so that a later entry for it does not overtake it.
      // Only the current page's actions count: the page that was left may hold the same cids.
      const blockedTargets = new Set(
        AwaitingActions.list(PageEpochs.registryEpoch).map(
          (entry) => entry.target,
        ),
      );

      let index = 0;

      while (index < ActionQueue.entries.length) {
        const queueEntry = ActionQueue.entries[index];

        const {
          action,
          epoch,
          actorKeyChanges,
          needsExactCount,
          pendingEntry,
          initResult,
        } = queueEntry;

        if (pendingEntry !== null && !PendingActions.has(epoch, pendingEntry)) {
          ActionQueue.removeAt(index);
          continue;
        }

        // Dropped whatever the page is doing: a stale entry has nothing to wait for.
        if (PageEpochs.isLeft(epoch)) {
          ActionQueue.removeAt(index);

          if (initResult) {
            $.#warnInitResultLeft(initResult);
          } else if (pendingEntry === null) {
            $.warnLeft(action);
          } else {
            $.dropUnlessSaved(epoch, pendingEntry);
          }

          continue;
        }

        if (!$.#canPageRunActions()) {
          break;
        }

        // Only once no page waits for its mount: until the mount takes in its data, it can't be told
        // whether the page's user is the one the tab took up while its code loaded (see
        // PageUser.isCurrent). Dropped while its component is blocked, though: it has nothing to
        // wait for then.
        if (!PageUser.isCurrent(epoch, actorKeyChanges, needsExactCount)) {
          ActionQueue.removeAt(index);

          if (initResult) {
            $.#warnInitResultUserChanged(initResult);
          } else {
            PendingActions.remove(epoch, pendingEntry);
            $.warnUserChanged(action, pendingEntry?.origin);
          }

          continue;
        }

        if (initResult) {
          ActionQueue.removeAt(index);

          try {
            $.#applyInitResult(initResult, epoch, actorKeyChanges);
          } catch (error) {
            firstError ??= error;
          }

          continue;
        }

        // A cid is text by construction, and reading a bitstring's text fills in nothing on it -
        // encoding it as a map key would cache its bytes on the action's own struct.
        const targetKey = Bitstring.toText(
          Erlang_Maps["get/2"](Type.atom("target"), action),
        );

        if (blockedTargets.has(targetKey)) {
          queueEntry.pendingEntry ??= PendingActions.add(
            epoch,
            action,
            actorKeyChanges,
            0,
            needsExactCount,
          );

          index++;
          continue;
        }

        if (pendingEntry?.origin) {
          if ($.#hasRunFromProcess) {
            $.#setProcessTimer();
            index++;
            continue;
          }

          $.#hasRunFromProcess = true;
        }

        ActionQueue.removeAt(index);
        PendingActions.remove(epoch, pendingEntry);

        // An action any user may run acts as the one logged in now. From here on it's that user's,
        // like the next action and the command it brings.
        const runActorKeyChanges =
          actorKeyChanges ?? PageUser.actorKeyChanges();

        let result;

        try {
          PendingActions.onRun(pendingEntry)?.();

          result = $.execute(action, epoch, runActorKeyChanges);
        } catch (error) {
          firstError ??= error;
          continue;
        }

        if (result instanceof Promise) {
          const awaitingEntry = AwaitingActions.add(
            epoch,
            targetKey,
            runActorKeyChanges,
          );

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
            // The component of a held result goes on waiting, until the result is applied.
            if (!$.#heldResults.has(awaitingEntry)) {
              AwaitingActions.remove(epoch, awaitingEntry);
            }

            // When the page was left meanwhile, its processes went on only for the action.
            ComponentProcesses.followPage();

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

  // Runs the queue with one more action from a process allowed. Called only from a timer: the walks a
  // microtask starts, as after an asynchronous action or for a next action, come before the browser can
  // paint, so they must not allow another one.
  static runForProcess() {
    $.#hasRunFromProcess = false;
    $.run();
  }

  // Says that an action was dropped because its page has been left. The origin is the one of the process
  // that dispatched the action, if one did.
  static warnLeft(action, origin = null) {
    $.#warnDropped(
      origin
        ? "dropped an action from a process whose page has been left, and won't report its later ones:"
        : "dropped an action dispatched on a page that has been left:",
      action,
      origin,
    );
  }

  // Says that the process, which dispatched the action after its page, the one of the given epoch, was
  // left, runs on because it isn't linked to a component of the page in the way that pauses it. Only once
  // for each process, since it can go on dispatching actions for as long as it runs. Says nothing when the
  // process is linked that way: it goes on only for an action that is under way then.
  //
  // Called only for an action that is kept. The component processes of a page end for good when the user
  // changed or no snapshot can restore the page, which drops the action. So a linked process that traps
  // exits, which outlives them for its shutdown with its link gone, isn't told that it has no link.
  // Deps: [:maps.get/2]
  static warnUnlessLinked(action, epoch, process) {
    // Checked first, since the other check goes over all the page's processes.
    if (
      $.#warnedProcesses.has(process) ||
      ComponentProcesses.isLinked(epoch, process)
    ) {
      return;
    }

    $.#warnedProcesses.add(process);

    console.warn(
      "Hologram: a process keeps running and dispatched an action after its page has been left, since it isn't linked to a component of the page in a way that pauses it. To pause it while the page is left, start it in an action with spawn_link or start_link. The action:",
      Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
    );
  }

  // Says that an action was dropped because the logged-in user changed since it was dispatched, or
  // since the process that dispatched it started, when its origin is given.
  static warnUserChanged(action, origin = null) {
    $.#warnDropped(
      origin
        ? "dropped an action from a process started before the logged-in user changed, and won't report its later ones:"
        : "dropped an action that was waiting to run when the logged-in user changed:",
      action,
      origin,
    );
  }

  // Adds the hint, which swappedArgumentsHint() gave before the action ran, to the error the action
  // failed with, when the error is that no action/3 handles the action. Such an error rejects a promise
  // when the component's process was suspended, as the action then starts later, and when the action
  // waited before it handed over to another module's action/3.
  static #addSwappedArgumentsHint(error, name, hint) {
    if (hint !== null && $.#isUnhandledActionError(error, name)) {
      error.addNote(hint);
    }
  }

  // Applies the results held for the page on screen, in the order they settled, as on a page that
  // stays, while the page can run actions. Each belongs to the page now, so it's applied under the
  // page's epoch, and under the count of changes of the logged-in user its entry holds, which is
  // kept up to date when the page is saved and restored. Returns the first error raised, if any:
  // like a queued action's, it doesn't stop the others.
  static #applyHeldResults() {
    const epoch = PageEpochs.registryEpoch;
    let firstError;

    const heldEntries = AwaitingActions.list(epoch)
      .filter((entry) => $.#heldResults.has(entry))
      .sort(
        (entry1, entry2) =>
          $.#heldResults.get(entry1).number - $.#heldResults.get(entry2).number,
      );

    for (const entry of heldEntries) {
      if (!$.#canPageRunActions()) {
        break;
      }

      const {apply} = $.#heldResults.get(entry);

      AwaitingActions.remove(epoch, entry);
      $.#heldResults.delete(entry);

      try {
        apply(epoch, entry.actorKeyChanges);
      } catch (error) {
        firstError ??= error;
      }
    }

    return firstError;
  }

  // Sends the command and opens the page a component's init put. An action queued behind them still
  // runs, since the page is left only once the next one arrives.
  static #applyInitResult(
    {target, nextCommand, nextPage},
    epoch,
    actorKeyChanges,
  ) {
    if (!Type.isNil(nextCommand)) {
      $.#sendNextCommand(nextCommand, target, epoch, actorKeyChanges);
    }

    if (!Type.isNil(nextPage)) {
      Navigation.goTo(nextPage);
    }
  }

  // Puts what an action returned in effect, once its batch is sealed (see #sealResult). The end time
  // is given for a held result, whose action ended before this. startedComponentStruct is the struct
  // the action started with (see ComponentRegistry.putComponentStruct).
  // Deps: [:maps.get/2]
  static #applyResult(
    resultComponentStruct,
    startedComponentStruct,
    name,
    target,
    startTime,
    epoch,
    actorKeyChanges,
    endTime = undefined,
  ) {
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

      $.#saveStruct(target, resultComponentStruct, startedComponentStruct);

      PerformanceTimer.record({
        kind: "action",
        name: Type.atomToString(name),
        ms: (endTime ?? performance.now()) - startTime,
      });

      console.log(
        "Hologram: action",
        `:${Type.atomToString(name)}`,
        "executed in",
        PerformanceTimer.diff(startTime, endTime),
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

  // Calls the action's function in its component's process. Returns its result, or a promise of it when
  // the action waits. The component's next action isn't run meanwhile (see AwaitingActions), so the
  // process is never in the middle of another one. The batch is in the slot whenever the process runs,
  // and out of it while the process waits, since other actions can run in full before it goes on. The
  // end needs no slot: the action names its batch then.
  //
  // During the action the process works for the action's page and the user of now, which run() has just
  // checked the action is for. The count the action was stamped with can be an older one (see
  // PageUser.isCurrent).
  static #callAction(componentModule, args, context, batch, target, epoch) {
    // TODO: in #2305, remove this branch and give the unit tests that need it a scheduler.
    if (ERTS.scheduler === null) {
      return Interpreter.callNamedFunction(
        componentModule,
        Type.atom("action"),
        Type.list(args),
        context,
      );
    }

    const actionFun = Interpreter.namedFunction(
      componentModule,
      "action",
      args,
      context,
    );

    const process = ComponentProcesses.take(epoch, target, componentModule);

    return ERTS.scheduler.runIn(process, actionFun, args, {
      origin: PageUser.originOf(epoch),
      switchIn: () => Hologram.dataLayer?.resumeBatch(batch),
      switchOut: () => Hologram.dataLayer?.suspendBatch(),
    });
  }

  // Whether the page is in a state to run an action, or to take in the result of one (see run).
  static #canPageRunActions() {
    return (
      PageEpochs.isSettled() && !PageMount.isMounting && !PageRender.isRendering
    );
  }

  // The rest of an asynchronous action, once its promise resolved.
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
    // the result is held whole for the page's restore: the struct, the next command, the render, the
    // next action, the next page. It's held also when the page is back already, and then the queue's
    // finally runs the queue at once, which applies it. With no snapshot the page can be restored
    // from, it's dropped whole, as the queue would drop the next action. The synchronous path needs
    // no such check: the queue compared the epoch just before running the action, and nothing can
    // navigate inside a synchronous call. The queue's finally goes on either way: the promise
    // resolves, or rejects when a result to be held has undeclared state (see #sealResult).
    if (PageEpochs.isLeft(epoch)) {
      const awaitingEntry = $.#restorableAwaitingEntry(epoch, target);

      if (awaitingEntry !== undefined) {
        $.#holdResult(
          awaitingEntry,
          resolved,
          batch,
          startedComponentStruct,
          componentModule,
          name,
          target,
          startTime,
        );

        return;
      }

      // The action's writes are not the page's: a batch outlives the page that made it, so it is
      // sealed as the action returned rather than dropped with the result.
      Hologram.dataLayer?.closeBatch(batch);

      // A batch of a user who logged out during the await was stamped when it opened, so the close
      // sets it aside, and the flush sends only the acting user's writes.
      Hologram.dataLayer?.flush();

      console.warn(
        "Hologram: dropped the result of an action whose page has been left:",
        Interpreter.inspect(name),
      );

      return;
    }

    $.#sealResult(resolved, batch, componentModule, name);
    $.#applyResult(
      resolved,
      startedComponentStruct,
      name,
      target,
      startTime,
      epoch,
      actorKeyChanges,
    );
  }

  // Holds the result of an action whose page has been left until the page is back (see
  // #applyHeldResults). The action itself has ended, so its writes are checked, sealed and sent now.
  // Its entry stays on the awaiting list, so its component goes on waiting on the restored page.
  static #holdResult(
    awaitingEntry,
    resultComponentStruct,
    batch,
    startedComponentStruct,
    componentModule,
    name,
    target,
    startTime,
  ) {
    const endTime = performance.now();

    $.#sealResult(resultComponentStruct, batch, componentModule, name);

    $.#heldResultCount += 1;

    $.#heldResults.set(awaitingEntry, {
      apply: (epoch, actorKeyChanges) =>
        $.#applyResult(
          resultComponentStruct,
          startedComponentStruct,
          name,
          target,
          startTime,
          epoch,
          actorKeyChanges,
          endTime,
        ),
      number: $.#heldResultCount,
    });

    Hologram.dataLayer?.flush();
  }

  // Whether the action failed because an action/3 has no clause for its name, or doesn't exist. The
  // raising frame tells such an error from the same one raised by another function the action called,
  // or by an action/3 that was called with another name. The frame's module can be another one than the
  // component's, whose action/3 can hand over to the action/3 of a module it shares with others.
  static #isUnhandledActionError(error, name) {
    if (!HologramBoxedError.isError(error)) {
      return false;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const reason = error.value;

    if (
      !Type.isAtom(reason) ||
      !["function_clause", "undef"].includes(Type.atomToString(reason))
    ) {
      return false;
    }

    const frame = CallStack.unboxTopFrame(Interpreter.boxStacktrace(error));

    return (
      frame !== null &&
      Interpreter.isStrictlyEqual(frame.function, Type.atom("action")) &&
      Type.isProperList(frame.arityOrArgs) &&
      Type.listLength(frame.arityOrArgs) === 3 &&
      Interpreter.isStrictlyEqual(Type.listHead(frame.arityOrArgs), name)
    );
  }

  // An action with no target goes to the component whose action put it.
  // Deps: [:maps.get/2, :maps.put/3]
  static #putNextAction(nextAction, target, epoch, actorKeyChanges) {
    if (Type.isNil(Erlang_Maps["get/2"](Type.atom("target"), nextAction))) {
      nextAction = Erlang_Maps["put/3"](
        Type.atom("target"),
        target,
        nextAction,
      );
    }

    const delay =
      Type.mapGet(nextAction, Type.atom("delay")) ?? Type.integer(0);

    // A next action belongs to whatever page its parent belonged to, so it inherits the parent's
    // stamp rather than reading the epoch afresh. That matters when the next action has a delay:
    // its timer can fire after a navigation, and the inherited stamp is what keeps it for its own
    // page instead of landing on a page that never produced it. (A parent that settles after a
    // navigation gets this far only once its page is restored, with the restored page's epoch - see
    // #applyHeldResults.) It inherits the parent's count of changes of the logged-in user too, so a
    // parent that was awaiting while someone logged in or out doesn't hand an action to the new
    // user.
    //
    // A next action with no delay runs before the browser paints, so that two components a chain
    // changes are never painted disagreeing. The browser paints between tasks, and a timer would
    // start a new one. The walk that ran a synchronous parent takes the action once the parent is
    // done. An asynchronous parent resolves when no walk is running, and the microtask starts one -
    // a microtask runs before the paint, and an error raised in it is an "error" event, the way a
    // timer-driven action's is, not the rejection of the parent's promise (see the result.finally
    // in run()). After a synchronous parent the microtask's walk finds nothing left that can run. A chain
    // with no delay doesn't yield until it ends, so an action that puts itself again with no delay
    // is an infinite loop.
    if (Type.isInteger(delay) && Type.integerToNumber(delay) === 0) {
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

  // The entry of the component's awaiting action on the list of the given epoch, whose page has been
  // left, when the page is back already or a snapshot in memory can bring it back. Undefined
  // otherwise. A component awaits one action at most, since its next one waits for it.
  static #restorableAwaitingEntry(epoch, target) {
    if (
      !PendingActions.isSamePage(epoch, PageEpochs.latest()) &&
      BackForward.restorableSnapshots(epoch).length === 0
    ) {
      return undefined;
    }

    const targetKey = Bitstring.toText(target);

    return AwaitingActions.list(epoch).find(
      (entry) => entry.target === targetKey,
    );
  }

  // Deps: [:maps.put/3]
  static #saveStruct(target, componentStruct, startedComponentStruct) {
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

    ComponentRegistry.putComponentStruct(
      target,
      savedComponentStruct,
      startedComponentStruct,
    );
  }

  // Checks what an action returned and seals its batch, before anything in the result takes effect.
  // Deps: [:maps.get/2]
  static #sealResult(resultComponentStruct, batch, componentModule, name) {
    // Checked against the module that ran the action. An action that fails it changes nothing: its
    // rows are dropped with it, as for an action that raises.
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

    // Sealed BEFORE the render of the result, so the one frame that follows shows the action's
    // state change and its data change together - which is the whole point of the batch boundary
    // being the action.
    Hologram.dataLayer?.closeBatch(batch);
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

  static #setProcessTimer() {
    if ($.#isProcessTimerSet) {
      return;
    }

    $.#isProcessTimerSet = true;

    setTimeout(() => {
      $.#isProcessTimerSet = false;
      $.runForProcess();
    });
  }

  // What to tell about an action that failed when the Hologram.dispatchAction call it came from looks
  // like one with swapped arguments (see ActionScheduler.swappedArgumentsHint), or null.
  // Deps: [:maps.get/2]
  static #swappedArgumentsHint(action) {
    if (!ActionScheduler.isFromJsInterop(action)) {
      return null;
    }

    return ActionScheduler.swappedArgumentsHint(
      Type.atomToString(Erlang_Maps["get/2"](Type.atom("name"), action)),
      Erlang_Maps["get/2"](Type.atom("target"), action),
    );
  }

  // Says why an action was dropped rather than run. Only once for the actions of one origin, since a
  // process can go on dispatching them for as long as it runs. The processes it spawned share its
  // origin, and the warning.
  // Deps: [:maps.get/2]
  static #warnDropped(message, action, origin) {
    if (origin) {
      if ($.#warnedOrigins.has(origin)) {
        return;
      }

      $.#warnedOrigins.add(origin);
    }

    console.warn(
      `Hologram: ${message}`,
      Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
    );
  }

  static #warnInitResultLeft({target}) {
    console.warn(
      "Hologram: dropped the command or page put in the init of a component on a page that has been left:",
      Interpreter.inspect(target),
    );
  }

  static #warnInitResultUserChanged({target}) {
    console.warn(
      "Hologram: dropped the command or page put in the init of a component that was waiting when the logged-in user changed:",
      Interpreter.inspect(target),
    );
  }
}

const $ = ActionRunner;
