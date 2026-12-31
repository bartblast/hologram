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
  // The boxed errors whose original value went on to the app's JS in their place, by that value. The
  // entry goes away once the value comes back, to Elixir code or to the browser. When JS catches the
  // value and drops it, the entry stays, so a later throw of the same object gets the old boxed error,
  // once. Nothing tells that throw apart from the same failure coming back late. When the value
  // comes back more than once, like from a promise that two tasks hold, only the first one gets it.
  static #passedErrors = new WeakMap();

  // The thrown objects that come from the runtime, though their class doesn't tell.
  static #runtimeErrors = new WeakSet();

  // What the app's JS threw, by the struct made from it. The struct's value can be a copy, like the map
  // of a plain object.
  static #thrownValues = new WeakMap();

  // Marks what the runtime threw before it goes through the app's JS, so that wrap() leaves it as it
  // is. A primitive can't be marked.
  static markRuntimeError(error) {
    if ($.#isObject(error)) {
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

  // Calls a function of the runtime that the app's JS called, and returns its result. What it throws is
  // marked with markRuntimeError(), unless it's a boxed error.
  static runRuntime(fn) {
    try {
      return fn();
    } catch (error) {
      if (!HologramBoxedError.is(error)) {
        $.markRuntimeError(error);
      }

      throw error;
    }
  }

  // Returns the boxed error that unwrap() gave the value for, or null when there's none, and forgets it.
  static takePassedError(value) {
    const error = $.#passedErrors.get(value) ?? null;
    $.#passedErrors.delete(value);

    return error;
  }

  // Returns the value to throw into the app's JS in place of an error that leaves Elixir code. For a
  // Hologram.JSError it's the value that JS threw in the first place, as JS code tells errors apart by
  // their class, name or code. Any other error is returned as it is, also a struct app code built or
  // changed, unless its value is a JS object. The boxed error is kept for when the value comes back, so
  // the Elixir stacktrace isn't lost. A primitive can't be a key, so it's wrapped again then.
  static unwrap(error) {
    if (!HologramBoxedError.isError(error)) {
      return error;
    }

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const struct = error.value;
    let original;

    if ($.#thrownValues.has(struct)) {
      original = $.#thrownValues.get(struct);
    } else {
      original = error.originalError;
      if (original === null) return error;
    }

    if ($.#isObject(original)) {
      $.#passedErrors.set(original, error);
    }

    return original;
  }

  // Returns the error to throw in place of what the app's JS threw. The errors of Elixir code and of
  // the runtime, which can pass through that JS, are returned as they are, and a value unwrap() gave
  // that JS becomes the boxed error it was given for. The report of a new error isn't built, as most of
  // them are caught by code that never reads it.
  static wrap(error) {
    const passedError = $.takePassedError(error);

    if (passedError !== null) return passedError;
    if ($.#isOwnError(error)) return error;

    const struct = $.#buildStruct(error);
    $.#thrownValues.set(struct, error);

    return HologramBoxedError.underived(struct);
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

  static #isObject(value) {
    return (
      (typeof value === "object" && value !== null) ||
      typeof value === "function"
    );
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
