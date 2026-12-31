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
import JsError from "../../assets/js/errors/js_error.mjs";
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

    describe("a JS error that left an Elixir callback", () => {
      let error, event, original, originalReportError;

      const assertReportedOnce = () => {
        sinon.assert.calledOnceWithExactly(event.preventDefault);
        sinon.assert.calledOnceWithExactly(globalThis.reportError, error);
        sinon.assert.calledOnceWithExactly(overlayShowStub, error);

        assert.equal(
          GlobalRegistry.get("lastBoxedError").module,
          "Hologram.JSError",
        );
      };

      beforeEach(() => {
        globalThis.Hologram.config.errorOverlay = true;
        originalReportError = globalThis.reportError;
        globalThis.reportError = sinon.stub();
        event = {preventDefault: sinon.spy()};

        original = new TypeError("offline");
        error = JsError.wrap(original);
        JsError.unwrap(error);
      });

      afterEach(() => {
        globalThis.reportError = originalReportError;
      });

      // The browser calls no listener for a reportError() made while it reports an error
      it("is reported as its boxed error for an error event", () => {
        UncaughtErrors.handle(original, event);

        assertReportedOnce();

        // The entry is gone, so the same value thrown by other JS isn't taken for this error
        assert.isNull(JsError.takePassedError(original));
      });

      it("is reported as its boxed error for an unhandledrejection event, which calls the listener again", () => {
        const nestedEvent = {preventDefault: sinon.spy()};
        const recordSpy = sinon.spy(GlobalRegistry, "set");

        globalThis.reportError.callsFake((reported) =>
          UncaughtErrors.handle(reported, nestedEvent),
        );

        try {
          UncaughtErrors.handle(original, event);

          assertReportedOnce();
          sinon.assert.calledOnce(recordSpy);
          sinon.assert.notCalled(nestedEvent.preventDefault);
        } finally {
          recordSpy.restore();
        }
      });

      it("is recorded again when it's thrown after a reportError() that threw", () => {
        const fault = new Error("my fault");
        globalThis.reportError.throws(fault);

        assert.throws(() => UncaughtErrors.handle(original, event), "my fault");
        sinon.assert.calledOnce(overlayShowStub);

        UncaughtErrors.handle(error, event);
        sinon.assert.calledTwice(overlayShowStub);
      });

      it("leaves the browser's entry for any other error", () => {
        UncaughtErrors.handle(boxedError(), event);
        UncaughtErrors.handle(new Error("my message"), event);
        UncaughtErrors.handle(undefined, event);

        sinon.assert.notCalled(event.preventDefault);
        sinon.assert.notCalled(globalThis.reportError);
      });
    });

    it("ignores a proxy around a boxed error, without running its traps", () => {
      const proxy = new Proxy(boxedError(), {
        getPrototypeOf() {
          throw new Error("my fault");
        },
      });

      UncaughtErrors.handle(proxy);

      sinon.assert.notCalled(overlayShowStub);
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
