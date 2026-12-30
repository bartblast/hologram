"use strict";

import Debouncer from "./debouncer.mjs";
import Dom from "./dom.mjs";

// Holds what a click that ran a $click_outside binding dispatches, until the click is over. A submit
// event that flushes a debounced $click_outside binding starts the same hold (see
// dispatchPastSubmit).
export default class ClickHold {
  // Made public to make tests easier
  // The hold on the dispatches of a click that ran a $click_outside binding, or of a submit event
  // that flushed one, or null while there is none (see hold and dispatchPastSubmit): the dispatches
  // that wait, in order, each a function that runs it, the $click_outside bindings that ran, as the
  // sets of their slots by element, and what ends the hold, the window's click listener and the
  // timer.
  static current = null;

  // Whether a submit event is running the debounced dispatches of its form, which a hold doesn't
  // apply to (see flushForm).
  static #isFlushingForm = false;

  // Puts a dispatch, a function that runs it, behind the ones that already wait for the release.
  // Called only while isHolding() is true.
  static defer(dispatch) {
    $.current.dispatches.push(dispatch);
  }

  // Dispatches the debounced $click_outside binding that a submit event is flushing (see
  // flushForm), with a hold on the dispatches that come after it, so the $submit action waits
  // behind it. The event is the click that armed the debounce, which can be the one that submits
  // the form or one from before it. The binding isn't recorded as one that ran in the hold: a later
  // click in the hold arms its debounce again.
  static dispatchPastSubmit(event, dispatch) {
    $.current ??= $.#start(event);

    const wasFlushingForm = $.#isFlushingForm;
    $.#isFlushingForm = false;

    try {
      dispatch();
    } finally {
      $.#isFlushingForm = wasFlushingForm;
    }
  }

  // Submit is a commit point: everything entered into the form is logically before it, so the
  // form's pending debounced dispatches run first. They run at once even when a click holds its
  // dispatches (see hold): pressing Enter in a field clicks the form's submit button, and what was
  // typed before that click has to render before the submit event's params are read from the form.
  //
  // The dispatch of a $click_outside binding is the exception. Its action can remove fields from the
  // form, so it waits until the params are read, as it does with no debounce (see
  // dispatchPastSubmit).
  //
  // A flushed dispatch can submit another form, whose flush ends inside this one. The $submit action
  // of that form isn't held, since this form's flush is still running.
  static flushForm(event) {
    const wasFlushingForm = $.#isFlushingForm;
    $.#isFlushingForm = true;

    try {
      Debouncer.flushWithin(event.target);
    } finally {
      $.#isFlushingForm = wasFlushingForm;
    }
  }

  // Whether a $click_outside binding, named by its element and its slot there, already ran in the
  // current hold. It dispatches once in a hold: a click on a label makes the browser click the
  // label's input too, and the binding would see both clicks, since its first action hasn't run in
  // between.
  static hasDispatched(element, slotKey) {
    return $.current?.slotsByElement.get(element)?.has(slotKey) ?? false;
  }

  // Holds the dispatches of a click until the click is over. Called when a $click_outside binding
  // dispatches during the click, not later from a debounce or throttle timer or from a flush. Its
  // listener comes first, in the document's capture phase: were its action to render there, an
  // element the render removes would lose its listeners and its connection to the document before
  // the click reached it. So would a form or an input, whose submit or change event the browser
  // fires only after the click, and a button whose popover or dialog the browser opens only then.
  // What the click and that event dispatch, actions, commands and links alike, waits behind the
  // $click_outside action and runs in the order it was dispatched, with the values of the markup
  // that was clicked.
  //
  // The hold ends with the click, on the window, when nothing can follow the click: an action run
  // inside the click can still do what browsers allow only there, like opening the keyboard for a
  // focused input. When a submit or change event can follow, or a popover or dialog can open, it
  // ends in a timer, which comes after that. The timer also ends the hold of a click that never
  // gets to the window, because its propagation was stopped. A control that opens a picker, like a
  // file input, is the exception: its change event comes once the user has picked, long after the
  // hold.
  //
  // Records the $click_outside binding, named by its element and its slot there, as one that ran in
  // the hold (see hasDispatched).
  static hold(event, element, slotKey) {
    $.current ??= $.#start(event);

    const {slotsByElement} = $.current;
    const slots = slotsByElement.get(element) ?? new Set();

    slotsByElement.set(element, slots.add(slotKey));
  }

  // Whether a submit event is running the debounced dispatches of its form.
  static isFlushingForm() {
    return $.#isFlushingForm;
  }

  // Whether what is dispatched now has to wait for the release.
  static isHolding() {
    return $.current !== null && !$.#isFlushingForm;
  }

  // Ends the hold on the dispatches of a click or a submit event and runs the ones that waited, in
  // order. Every one runs when one raises, and the first error is raised at the end.
  static release() {
    if ($.current === null) {
      return;
    }

    const {dispatches, listener, timer} = $.current;

    $.current = null;
    window.removeEventListener("click", listener);
    clearTimeout(timer);

    let firstError;

    for (const dispatch of dispatches) {
      try {
        dispatch();
      } catch (error) {
        firstError ??= error;
      }
    }

    if (firstError !== undefined) {
      throw firstError;
    }
  }

  // Whether the browser can act on the click once it is over: fire a submit or change event, or open
  // or close the popover or dialog a button names, for which the button has to be in the document.
  // A click on a label clicks its input.
  static #canBrowserActAfterClick(event) {
    if (event.defaultPrevented) {
      return false;
    }

    // The document, which a script can click, has no closest().
    const control = Dom.wrap(event.target).closest?.("button, input, label");

    if (!control) {
      return false;
    }

    return (
      control.tagName !== "BUTTON" ||
      control.form !== null ||
      control.hasAttribute("popovertarget") ||
      control.hasAttribute("commandfor")
    );
  }

  static #start(event) {
    const listener = (windowEvent) => {
      // A listener can click another element while the click is on its way.
      if (windowEvent === event && !$.#canBrowserActAfterClick(event)) {
        $.release();
      }
    };

    window.addEventListener("click", listener);

    return {
      dispatches: [],
      listener: listener,
      slotsByElement: new Map(),
      timer: setTimeout(() => $.release(), 0),
    };
  }
}

const $ = ClickHold;
