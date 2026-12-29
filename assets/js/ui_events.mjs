"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import ClickHold from "./click_hold.mjs";
import Client from "./client.mjs";
import Dispatch from "./dispatch.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import Interpreter from "./interpreter.mjs";
import Navigation from "./navigation.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageMount from "./page_mount.mjs";
import PagePrefetch from "./page_prefetch.mjs";
import PageUser from "./page_user.mjs";
import Type from "./type.mjs";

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

// Turns an event that has a binding into the action or command the binding names.
export default class UiEvents {
  // Processes a UI event and returns a dispatch function that runs the resulting action or
  // command, or null when the binding is disabled or the event is ignored. The edge concerns
  // that must happen during the event itself - the disabled-binding check, the ignored-event
  // check, preventDefault, stopPropagation, and reading the event payload (the browser nulls
  // currentTarget once dispatch returns) - run synchronously here. Callers invoke the returned
  // dispatch immediately, or hand it to the debouncer so that only the dispatch is deferred
  // while preventDefault still takes effect on every event. During a hold, which a click or a
  // submit event starts, the returned dispatch only puts the action or command on the list that
  // waits for the release (see ClickHold).
  static handle(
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

    const eventImpl = $.#getImplementation(eventType);

    if (eventImpl.isEventIgnored(event)) {
      return null;
    }

    $.#applyModifiers(
      event,
      eventImpl,
      allowDefault,
      stopPropagation,
      forcePreventDefault,
    );

    // Some events need a change made to them while their listener still runs, like the placeholder
    // data a drag needs to start in Firefox. It runs after the disabled and ignored checks, so a nil
    // binding leaves the event alone.
    eventImpl.prepareEvent?.(event);

    const eventParam = eventImpl.buildEventParam(event);
    const eventTarget = event.target;

    // The dispatch below can run later than the event that caused it - a debounce, a throttle or a
    // hold (see ClickHold) delays it, and a navigation can start in between - so the page the
    // user acted on is recorded now, while it is still the page on screen, and so is the logged-in
    // user it was acting as.
    const context = {
      event,
      eventTarget,
      epoch: PageEpochs.domEpoch,
      actorKeyChanges: PageUser.actorKeyChanges(),
    };

    return () => {
      const dispatch = Dispatch.fromSpecDom(
        dispatchSpecDom,
        defaultTarget,
        eventParam,
      );

      if (!ClickHold.isHolding()) {
        return $.#runDispatch(dispatch, context);
      }

      const actionName = Dispatch.isAction(dispatch)
        ? $.#getActionName(dispatch)
        : null;

      // Renders nothing and sends nothing that an action could depend on.
      if (actionName === "__prefetch_page__") {
        return $.#runDispatch(dispatch, context);
      }

      // The navigation begins at the click, so that it takes over from a page still on its way.
      if (actionName === "__load_prefetched_page__") {
        Navigation.begin();
      }

      ClickHold.defer(() => $.#runDispatch(dispatch, context));
    };
  }

  static #applyModifiers(
    event,
    eventImpl,
    allowDefault,
    stopPropagation,
    forcePreventDefault,
  ) {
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
  }

  // Deps: [:maps.get/2]
  static #getActionName(action) {
    return Erlang_Maps["get/2"](Type.atom("name"), action).value;
  }

  static #getImplementation(eventType) {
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

  // Deps: [:maps.get/3]
  static #runAction(dispatch, context) {
    const {event, eventTarget, epoch, actorKeyChanges} = context;

    switch ($.#getActionName(dispatch)) {
      case "__load_prefetched_page__":
        return PagePrefetch.load(dispatch, eventTarget);

      // The press is checked here rather than in PointerEvent.isEventIgnored(), because an app's
      // own $pointer_down binding must still run for every press.
      case "__prefetch_page__":
        if (!PagePrefetch.canPressNavigate(event)) {
          return;
        }

        return PagePrefetch.prefetch(dispatch, eventTarget);

      default: {
        const delay = Erlang_Maps["get/3"](
          Type.atom("delay"),
          dispatch,
          Type.integer(0),
        );

        // Enqueuing directly keeps an undelayed dispatch synchronous on a stable page, unless a
        // hold delays it - an idle queue runs it at once - which is what lets a raising action
        // reach the "error" event the feature tests read.
        if (delay.value === 0n) {
          return ActionScheduler.enqueue(dispatch, epoch, actorKeyChanges);
        } else {
          return ActionScheduler.schedule(dispatch, epoch, actorKeyChanges);
        }
      }
    }
  }

  // Runs an action or sends a command. The context is what was recorded during the event.
  static #runDispatch(dispatch, context) {
    return Dispatch.isAction(dispatch)
      ? $.#runAction(dispatch, context)
      : $.#sendCommand(dispatch, context);
  }

  // Deps: [:maps.get/2]
  static #sendCommand(dispatch, context) {
    const {epoch, actorKeyChanges} = context;

    // Only a page that has been left can dispatch a command while a transition is open. The
    // markup a navigation patches in carries no bindings until the mount's first render wires
    // them, so every binding live in that time is the left page's: after a history restore
    // has moved the registry on, and through the mount that follows it, up to the render that
    // replaces the left page's markup. Sent then, the command would name the left page's
    // components to the page the registry answers for - so it is dropped, as the queue drops
    // an action whose page has been left.
    if (
      PageEpochs.isLeft(epoch) ||
      !PageEpochs.isSettled() ||
      PageMount.isMounting
    ) {
      console.warn(
        "Hologram: dropped a command dispatched on a page that has been left:",
        Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), dispatch)),
      );
    } else if (!PageUser.isCurrent(epoch, actorKeyChanges)) {
      // A debounce or a throttle held it while someone logged in or out. The server would run
      // it as the new user, with what the previous one typed.
      console.warn(
        "Hologram: dropped a command that was waiting to be sent when the logged-in user changed:",
        Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), dispatch)),
      );
    } else {
      Client.sendCommand(dispatch, epoch);
    }
  }
}

const $ = UiEvents;
