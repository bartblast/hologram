"use strict";

import {
  assert,
  defineRuntimeGlobals,
  setDevTools,
  sinon,
} from "./support/helpers.mjs";

import CallStack from "../../assets/js/erts/call_stack.mjs";
import DevTools from "../../assets/js/dev_tools.mjs";
import GlobalRegistry from "../../assets/js/global_registry.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramBoxedError from "../../assets/js/errors/boxed_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import Type from "../../assets/js/type.mjs";
import UncaughtErrors from "../../assets/js/uncaught_errors.mjs";

defineRuntimeGlobals();

describe("UncaughtErrors", () => {
  describe("handle()", () => {
    let originalBoxedError, overlayShowStub;

    const boxedError = () =>
      new HologramBoxedError(Type.errorStruct("MyError", "my message"));

    beforeEach(() => {
      CallStack.reset();
      originalBoxedError = globalThis.Hologram.lastBoxedError;
      setDevTools();
      overlayShowStub = sinon.stub(DevTools, "showUncaughtError");
      globalThis.Hologram.config.errorOverlay = false;
    });

    afterEach(() => {
      overlayShowStub.restore();
      Hologram.devTools = null;
      globalThis.Hologram.config.errorOverlay = false;

      if (originalBoxedError === undefined) {
        delete globalThis.Hologram.lastBoxedError;
      } else {
        globalThis.Hologram.lastBoxedError = originalBoxedError;
      }
    });

    // The overlay reads the frames and the message off the error itself, so
    // it is handed the error rather than the report rendered from it.
    it("renders the error in the page when the overlay is enabled", () => {
      globalThis.Hologram.config.errorOverlay = true;

      const error = boxedError();

      UncaughtErrors.handle(error);

      sinon.assert.calledOnceWithExactly(overlayShowStub, error);
    });

    it("keeps the error out of the page when the overlay is disabled", () => {
      UncaughtErrors.handle(boxedError());

      sinon.assert.notCalled(overlayShowStub);
    });

    it("records the error in a build without the dev tools", () => {
      Hologram.devTools = null;
      globalThis.Hologram.config.errorOverlay = true;

      UncaughtErrors.handle(boxedError());

      sinon.assert.notCalled(overlayShowStub);

      assert.deepStrictEqual(GlobalRegistry.get("lastBoxedError"), {
        module: "MyError",
        message: "my message",
      });
    });

    it("records the error for the feature test helpers", () => {
      UncaughtErrors.handle(boxedError());

      assert.deepStrictEqual(GlobalRegistry.get("lastBoxedError"), {
        module: "MyError",
        message: "my message",
      });
    });

    // Deriving here a second time would fault the same way the first one did,
    // leaving the error unreported - the very thing the reader needs to see.
    it("records an error that failed to derive its message, naming the fault", () => {
      const normalizeErrorStub = sinon
        .stub(Interpreter, "normalizeError")
        .callsFake(() => {
          throw new TypeError("my fault");
        });

      const error = new HologramBoxedError(Type.atom("badarg"));

      normalizeErrorStub.restore();

      UncaughtErrors.handle(error);

      assert.deepStrictEqual(GlobalRegistry.get("lastBoxedError"), {
        module: "ArgumentError",
        message: "argument error (message derivation failed: my fault)",
      });
    });

    it("ignores an error raised outside the runtime", () => {
      globalThis.Hologram.config.errorOverlay = true;

      const error = new Error("my message");

      UncaughtErrors.handle(error);

      assert.equal(error.message, "my message");
      sinon.assert.notCalled(overlayShowStub);
    });
  });
});
