"use strict";

import ActionQueue from "./action_queue.mjs";
import ActionRunner from "./action_runner.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Interpreter from "./interpreter.mjs";
import JsInterop from "./js_interop.mjs";
import PageCode from "./page_code.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageUser from "./page_user.mjs";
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

  // Public API for dispatching actions from JavaScript.
  // Converts plain JS values to Hologram types and schedules the action for execution.
  // Example: globalThis.Hologram.dispatchAction("increment", "page", {amount: 5})
  static dispatch(actionName, target, params = {}) {
    const action = Type.actionStruct({
      name: JsInterop.atomFromName(actionName),
      params: JsInterop.boxActionParam(params),
      target: Type.bitstring(target),
    });

    // Everything arriving here comes from script the page's own markup carries, so it belongs to
    // the page on screen - which during a transition is not yet the page the registry answers
    // for. The stamp is what lets it wait for that page's mount instead of resolving against the
    // page being left.
    $.schedule(action, PageEpochs.domEpoch);
  }

  // Forgets what is buffered. The array is replaced, not emptied in place.
  static dropPendingJsInterop() {
    $.pendingJsInteropActions = [];
  }

  // Puts an action on the queue and runs the queue: a DOM event's dispatch, a timer schedule set,
  // a command's reply, a server push. A mount and a render put their own actions on the queue
  // directly, through enqueueAfterDelay, since they run it themselves once they are done. An action
  // carries the epoch of the page it was reasoning about when it was created, and how many times
  // the logged-in user had changed by then, and ActionRunner.run compares both against where the
  // client has got to by the time the action reaches the head of the queue. A pushed action is
  // marked as such (see schedulePushed).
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

    actions.forEach(([actionName, target, params]) => {
      let action;

      try {
        action = Type.actionStruct({
          name: JsInterop.atomFromName(actionName),
          params: JsInterop.boxActionParam(params),
          target: Type.bitstring(target),
        });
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

  // Deps: [:maps.get/2, :maps.put/3]
  static queueServerInits() {
    for (const [cid, entry] of Type.mapEntries(ComponentRegistry.entries)) {
      const componentStruct = Erlang_Maps["get/2"](Type.atom("struct"), entry);

      const nextAction =
        Type.mapGet(componentStruct, Type.atom("next_action")) ?? Type.nil();

      if (!Type.isNil(nextAction)) {
        ComponentRegistry.clearNextAction(cid);

        let actionWithTarget = nextAction;

        // For an action that isn't a map, maps.put/3 raises the badmap error.
        if (
          !Type.isMap(nextAction) ||
          Type.isNil(Type.mapGet(nextAction, Type.atom("target")) ?? Type.nil())
        ) {
          actionWithTarget = Erlang_Maps["put/3"](
            Type.atom("target"),
            cid,
            nextAction,
          );
        }

        $.enqueueAfterDelay(actionWithTarget, PageEpochs.registryEpoch);
      }
    }
  }

  // Runs the action once its delay has elapsed. The timer's callback is a new task, so the browser
  // can paint before the action runs, with no delay too.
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
  ) {
    // The server sends a command's next_action unchecked, so it can be any term.
    if (!Type.isMap(action)) {
      Interpreter.raiseFramelessError(["badmap", action]);
    }

    const delay = Type.mapGet(action, Type.atom("delay")) ?? Type.integer(0);

    setTimeout(() => {
      $.enqueue(action, epoch, actorKeyChanges, isPushed);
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
  // echo - takes the page whose components the registry holds when it arrives, since its target was
  // found among them. So one that arrives while a history restore waits for its page's code belongs
  // to the page being left, and the queue drops it as stale, even when the restored page holds a
  // component with the same cid. A navigation while the chunks are fetched leaves the action
  // stamped with the page it arrived on, and the queue drops it the same way. The count of
  // changes of the logged-in user is read on arrival too - for a command reply after the reply's
  // user has been taken up, so a sign-in's own action runs - and a change of user while the chunks
  // are fetched drops it the same way.
  //
  // The action goes on the queue marked as pushed: it was sent for the user the tab followed when
  // it arrived, so a mount that takes up another user doesn't keep it the way it keeps what the
  // page's own scripts dispatched (see PageUser.isCurrent).
  // Deps: [:maps.get/2]
  static schedulePushed(
    action,
    chunkDigests,
    epoch = PageEpochs.componentsEpoch,
    actorKeyChanges = PageUser.actorKeyChanges(),
  ) {
    PageCode.requestChunks(chunkDigests);

    if (ScriptRegistry.isLoaded(chunkDigests)) {
      $.schedule(action, epoch, actorKeyChanges, true);
      return;
    }

    ScriptRegistry.whenLoaded(chunkDigests).then(
      () => $.schedule(action, epoch, actorKeyChanges, true),
      (digest) => {
        console.warn(
          "Hologram: dropped a pushed action whose chunk failed to load:",
          Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), action)),
          digest,
        );
      },
    );
  }

  // Takes over what the shim buffered while the runtime was starting (see queuePendingJsInterop).
  static takeOverShim() {
    $.pendingJsInteropActions = globalThis.Hologram._pendingJsInteropActions;
    delete globalThis.Hologram._pendingJsInteropActions;
  }
}

const $ = ActionScheduler;
