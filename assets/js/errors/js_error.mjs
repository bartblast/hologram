"use strict";

import HologramBoxedError from "./boxed_error.mjs";
import HologramInterpreterError from "./interpreter_error.mjs";
import HologramRuntimeError from "./runtime_error.mjs";
import Interpreter from "../interpreter.mjs";
import JsInterop from "../js_interop.mjs";
import ProcessExit from "./process_exit.mjs";
import Type from "../type.mjs";

const UNPRINTABLE_VALUE = "unprintable JavaScript value";

// Turns what the app's JS throws into a Hologram.JSError, at the places where Elixir code meets that
// JS. Compiled code catches only boxed errors, so that it can't hide a bug of the runtime.
export default class JsError {
  // The thrown objects that come from the runtime, though their class doesn't tell.
  static #runtimeErrors = new WeakSet();

  // Marks what the runtime threw before it goes through the app's JS, so that wrap() leaves it as it
  // is. A primitive can't be marked.
  static markRuntimeError(error) {
    if (
      (typeof error === "object" && error !== null) ||
      typeof error === "function"
    ) {
      $.#runtimeErrors.add(error);
    }
  }

  // Calls a function that runs the app's JS, and returns its result. What it throws goes through
  // wrap().
  static run(fn) {
    try {
      return fn();
    } catch (error) {
      throw $.wrap(error);
    }
  }

  // Returns the error to throw in place of what the app's JS threw. The errors of Elixir code and of
  // the runtime, which can pass through that JS, are returned as they are. The report of a new error
  // isn't built, as most of them are caught by code that never reads it.
  static wrap(error) {
    return $.#isOwnError(error)
      ? error
      : HologramBoxedError.underived($.#buildStruct(error));
  }

  // Runs a step that uses the thrown value, and returns the fallback when it throws. An exit signal that
  // ended the process in the step is thrown on, since nothing may go on after it. Reading the value can
  // run the app's JS, like a getter, which can catch an error of Elixir code and let it out to the
  // browser later. So the deferring flag is off, unless the step can't run such JS.
  static #attempt(step, fallback, deferring = false) {
    const previous = HologramBoxedError.deferring;
    HologramBoxedError.deferring = deferring;

    try {
      return step();
    } catch (error) {
      if (ProcessExit.is(error)) {
        throw error;
      }

      return fallback;
    } finally {
      HologramBoxedError.deferring = previous;
    }
  }

  static #buildStruct(thrown) {
    const boxed = $.#attempt(() => JsInterop.box(thrown), null);

    const {name, message} = $.#errorTexts(thrown) ?? {
      name: null,
      message: $.#valueText(thrown, boxed),
    };

    return Type.struct("Hologram.JSError", [
      [Type.atom("__exception__"), Type.boolean(true)],
      [Type.atom("message"), Type.bitstring(message)],
      [Type.atom("name"), name === null ? Type.nil() : Type.bitstring(name)],
      [Type.atom("value"), boxed ?? JsInterop.boxOpaqueNativeValue(thrown)],
    ]);
  }

  // Returns the name and the message of a thrown error, or null for a value that isn't an error. An
  // error of another realm, like an iframe, isn't an instance of this realm's Error, so an object with
  // both texts counts too.
  static #errorTexts(value) {
    const isInstance = $.#attempt(() => value instanceof Error, false);

    if (!isInstance && (typeof value !== "object" || value === null)) {
      return null;
    }

    const name = $.#attempt(() => $.#stringOrNull(value.name), null);

    const readMessage = () => $.#stringOrNull(value.message);

    if (isInstance) {
      return {
        name,
        message: $.#attempt(() => readMessage() ?? "", UNPRINTABLE_VALUE),
      };
    }

    const message = $.#attempt(readMessage, null);

    return name === null || message === null ? null : {name, message};
  }

  static #isOwnError(error) {
    return (
      HologramBoxedError.is(error) ||
      ProcessExit.is(error) ||
      $.#runtimeErrors.has(error) ||
      $.#attempt(
        () =>
          error instanceof HologramInterpreterError ||
          error instanceof HologramRuntimeError,
        false,
      )
    );
  }

  static #stringOrNull(value) {
    return typeof value === "string" ? value : null;
  }

  // The text of a thrown value that isn't an error. Takes also what the value was boxed to, or null
  // when that failed.
  static #valueText(value, boxed) {
    const isContainer = $.#attempt(
      () => Array.isArray(value) || JsInterop._isPlainObject(value),
      false,
    );

    if (!isContainer) {
      return $.#attempt(() => String(value), UNPRINTABLE_VALUE);
    }

    // Only Elixir code runs here, and nothing reads what it raises, so the report isn't built, which
    // could load the code for error messages.
    return boxed === null
      ? UNPRINTABLE_VALUE
      : $.#attempt(() => Interpreter.inspect(boxed), UNPRINTABLE_VALUE, true);
  }
}

const $ = JsError;
