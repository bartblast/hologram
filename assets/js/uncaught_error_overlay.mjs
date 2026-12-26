"use strict";

import ErrorOverlay from "./error_overlay.mjs";
import Interpreter from "./interpreter.mjs";
import ProcessExit from "./errors/process_exit.mjs";
import Stacktrace from "./stacktrace.mjs";
import Type from "./type.mjs";

const OVERLAY_ID = "hologram-uncaught-error-overlay";

// The applications a frame comes from when it isn't the page's own code. Frames
// from these read in one tone throughout, so the app's own frames stand out of
// the run instead of having to be found in it. A frame naming no application is
// taken to be the app's own, since an unknown one is likelier to be the page's
// code than the framework under it.
const FRAMEWORK_APPS = new Set([
  "elixir",
  "erts",
  "hologram",
  "kernel",
  "stdlib",
]);

// The overlay reporting an uncaught client error in the page. Dismissable,
// since a runtime error often leaves the rest of the page usable.
//
// What it shows is what the console shows, in the tones it renders: what was
// raised, then a frame at a time, each split into where it came from and what
// was running there. Those parts are taken from the frames as data rather than
// read back out of the rendered report - the rendering is Elixir's shape, and
// telling a message from the frames below it, or a location from what follows
// it, is what reading that shape can't do reliably. A FunctionClauseError
// indents the arguments it lists exactly as a frame is indented.
export default class UncaughtErrorOverlay {
  static hide() {
    ErrorOverlay.hide(OVERLAY_ID);
  }

  static show(error) {
    ErrorOverlay.show({
      content: $.#toLines(error),
      dismissable: true,
      heading: "Runtime Error",
      id: OVERLAY_ID,
    });
  }

  static #toFrameSegments(frame) {
    let parts;

    try {
      parts = Stacktrace.frameParts(frame);
    } catch (error) {
      // An exit signal ended the process in the middle of the rendering.
      if (ProcessExit.is(error)) {
        throw error;
      }

      // A stacktrace the app raised with can hold a malformed frame, which must
      // not keep the error from being shown.
      return [{text: `    ${Interpreter.inspect(frame)}`, tone: "body"}];
    }

    const {app, appName, location, running} = parts;

    if (appName !== null && FRAMEWORK_APPS.has(appName)) {
      return [{text: `    ${app}${location}${running}`, tone: "chrome"}];
    }

    const segments = [{text: `    ${app}`, tone: "chrome"}];

    if (location !== "") {
      segments.push({text: location, tone: "meta"});
    }

    segments.push({text: running, tone: "body"});

    return segments;
  }

  static #toLines(error) {
    // The message is one line, newlines and all, so a message running over
    // several of them is set apart from the frames once rather than broken up
    // by the spacing that does it.
    // Built from the parts rather than read off the message, which carries the
    // whole report for the browser to print.
    const message = [
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      {text: `** (${error.type}) ${error.text}`, tone: "banner"},
    ];

    const frames = Array.from(
      Type.listItems(Interpreter.boxFullStacktrace(error)),
      (frame) => $.#toFrameSegments(frame),
    );

    return [message, ...frames];
  }
}

const $ = UncaughtErrorOverlay;
