"use strict";

import GlobalRegistry from "./global_registry.mjs";
import Hologram from "./hologram.mjs";
import HologramBoxedError from "./errors/boxed_error.mjs";
import JsError from "./errors/js_error.mjs";

export default class UncaughtErrors {
  // The boxed error that handle() is giving to reportError(), or null.
  static #reporting = null;

  // Records an uncaught boxed error and puts it in the page. Takes what was thrown and the browser's
  // event that reports it.
  //
  // A boxed error isn't written to the console here: it carries the whole report
  // as its message, so the entry the browser writes for an error nobody caught
  // holds the Elixir frames and the JavaScript stack below them - one entry,
  // and its stack stays the structured one the devtools resolve through the
  // bundle's source maps.
  //
  // A JS error that left an Elixir callback was thrown as the JS value it was made from (see
  // JsError.unwrap()), so the browser's entry would have no Elixir frames. That entry is prevented, and
  // reportError() makes the browser write one for the boxed error. Unlike an entry of console.error(),
  // it counts as an uncaught error, which is what fails a Wallaby test.
  //
  // The boxed error is recorded here, not in the event that reportError() fires. The browser fires none
  // for an "error" event, as it's reporting an error already. It fires one for an "unhandledrejection"
  // event, and #reporting makes that nested call do nothing, so the error isn't recorded twice.
  // reportError() is called right away, as Safari fires no event for it from a microtask, and a task can
  // run after Wallaby has read the log.
  static handle(thrown, event) {
    if (thrown === $.#reporting) return;

    const passedError = JsError.takePassedError(thrown);

    if (passedError === null) {
      if (HologramBoxedError.is(thrown)) $.#record(thrown);
      return;
    }

    event.preventDefault();
    $.#record(passedError);
    $.#reporting = passedError;

    try {
      reportError(passedError);
    } finally {
      $.#reporting = null;
    }
  }

  static #record(error) {
    // Read by the feature test helpers, which assert against the error the
    // page last raised. Both parts are taken as the error derived them, so an
    // error that failed to derive is still reported, with the fault named.
    GlobalRegistry.set("lastBoxedError", {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      module: error.type,
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      message: error.text,
    });

    if (globalThis.Hologram.config.errorOverlay) {
      Hologram.devTools?.showUncaughtError(error);
    }
  }
}

const $ = UncaughtErrors;
