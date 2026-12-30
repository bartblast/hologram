"use strict";

import {
  assert,
  defineRuntimeGlobals,
  hideFormProperties,
  sinon,
} from "./support/helpers.mjs";

import ActionQueue from "../../assets/js/action_queue.mjs";
import ActionRunner from "../../assets/js/action_runner.mjs";
import ClickHold from "../../assets/js/click_hold.mjs";
import Debouncer from "../../assets/js/debouncer.mjs";
import Type from "../../assets/js/type.mjs";
import UiEvents from "../../assets/js/ui_events.mjs";

defineRuntimeGlobals();

const cid1 = Type.bitstring("my_component_1");

describe("ClickHold", () => {
  describe("dispatchPastSubmit() and flushForm()", () => {
    let clock, executeActionStub, form;

    const dispatch = (name) =>
      UiEvents.handle(
        new window.MouseEvent("click"),
        "click",
        Type.keywordList([[Type.atom("text"), Type.bitstring(name)]]),
        cid1,
      );

    const executedNames = () =>
      executeActionStub
        .getCalls()
        .map((call) =>
          Type.atomToString(Type.mapGet(call.args[0], Type.atom("name"))),
        );

    beforeEach(() => {
      clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      ActionQueue.entries = [];
      executeActionStub = sinon.stub(ActionRunner, "execute");

      form = document.createElement("form");
      form.innerHTML = "<input>";
    });

    afterEach(() => {
      Debouncer.cancelAll();
      ClickHold.release();
      ActionQueue.entries = [];
      clock.restore();
      sinon.restore();
    });

    it("runs the form's debounced dispatches at once while a click is held", () => {
      Debouncer.run(form.firstChild, 0, 1000, dispatch("typed"));

      ClickHold.hold(new window.MouseEvent("click"), {}, 0);
      dispatch("close")();

      ClickHold.flushForm({target: form});
      assert.deepStrictEqual(executedNames(), ["typed"]);

      // What comes after the flush is held again.
      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), ["typed"]);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["typed", "close", "submit"]);
    });

    it("runs the rest of the form's debounced dispatches at once after one submits another form", () => {
      const otherForm = document.createElement("form");

      Debouncer.run(form.firstChild, 0, 1000, () =>
        ClickHold.flushForm({target: otherForm}),
      );

      Debouncer.run(form.firstChild, 1, 1000, dispatch("typed"));

      ClickHold.hold(new window.MouseEvent("click"), {}, 0);

      ClickHold.flushForm({target: form});
      assert.deepStrictEqual(executedNames(), ["typed"]);

      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), ["typed"]);
    });

    it("runs a debounced dispatch before the form's fields are read when another one submits another form and then moves focus off its field", () => {
      const container = document.createElement("div");
      container.innerHTML =
        '<form id="outer"><input name="a"><input name="b"></form><form id="other"></form>';

      const [outerForm, otherForm] = container.children;
      const [inputA, inputB] = outerForm.children;
      const flushFocus = (event) => Debouncer.flush(event.target);
      let fields;

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      executeActionStub.callsFake(() => (inputB.value = "typed"));
      otherForm.addEventListener("submit", (event) => event.preventDefault());

      outerForm.addEventListener("submit", (event) => {
        event.preventDefault();
        fields = Object.fromEntries(new FormData(outerForm));
      });

      document.body.appendChild(container);
      document.addEventListener("submit", ClickHold.flushForm, true);
      document.addEventListener("focusout", flushFocus);

      try {
        inputB.focus();

        Debouncer.run(inputA, 0, 1000, () => {
          otherForm.requestSubmit();
          inputB.blur();
        });

        Debouncer.run(inputB, 0, 1000, dispatch("typed"));

        ClickHold.hold(new window.MouseEvent("click"), {}, 0);
        outerForm.requestSubmit();
      } finally {
        document.removeEventListener("submit", ClickHold.flushForm, true);
        document.removeEventListener("focusout", flushFocus);
        container.remove();
      }

      assert.deepStrictEqual(executedNames(), ["typed"]);
      assert.deepStrictEqual(fields, {a: "", b: "typed"});
    });

    it("runs a dispatch past the submit event, before the ones that come after the flush", () => {
      const click = new window.MouseEvent("click");

      Debouncer.run(form.firstChild, 0, 1000, () =>
        ClickHold.dispatchPastSubmit(click, dispatch("close")),
      );

      Debouncer.run(form.firstChild, 1, 1000, dispatch("typed"));

      ClickHold.flushForm({target: form});
      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), ["typed"]);

      clock.tick(0);
      assert.isNull(ClickHold.current);
      assert.deepStrictEqual(executedNames(), ["typed", "close", "submit"]);
    });

    it("puts a dispatch past the submit event behind what a click already holds", () => {
      const click = new window.MouseEvent("click");
      const menu = {};

      ClickHold.hold(click, menu, 0);
      dispatch("other_close")();

      Debouncer.run(form.firstChild, 0, 1000, () =>
        ClickHold.dispatchPastSubmit(click, dispatch("close")),
      );

      ClickHold.flushForm({target: form});
      assert.isFalse(ClickHold.hasDispatched(form.firstChild, 0));
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["other_close", "close"]);
    });

    it("keeps the hold when a debounced dispatch raises", () => {
      const error = new Error("my message");

      Debouncer.run(form.firstChild, 0, 1000, () => {
        throw error;
      });

      ClickHold.hold(new window.MouseEvent("click"), {}, 0);

      assert.throws(() => ClickHold.flushForm({target: form}), error);

      dispatch("submit")();
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["submit"]);
    });
  });

  describe("hasDispatched()", () => {
    const menu = {};

    afterEach(() => {
      ClickHold.release();
    });

    it("is false without a hold", () => {
      assert.isFalse(ClickHold.hasDispatched(menu, 0));
    });

    it("is true for a binding that ran in the hold", () => {
      ClickHold.hold(new window.MouseEvent("click"), menu, 0);

      assert.isTrue(ClickHold.hasDispatched(menu, 0));
    });

    it("is true for every binding that ran in the hold", () => {
      const click = new window.MouseEvent("click");
      const otherMenu = {};

      ClickHold.hold(click, menu, 0);
      ClickHold.hold(click, menu, 1);
      ClickHold.hold(click, otherMenu, 0);

      assert.isTrue(ClickHold.hasDispatched(menu, 0));
      assert.isTrue(ClickHold.hasDispatched(menu, 1));
      assert.isTrue(ClickHold.hasDispatched(otherMenu, 0));
    });

    it("is false for another slot of the element", () => {
      ClickHold.hold(new window.MouseEvent("click"), menu, 0);

      assert.isFalse(ClickHold.hasDispatched(menu, 1));
    });

    it("is false for the same slot of another element", () => {
      ClickHold.hold(new window.MouseEvent("click"), menu, 0);

      assert.isFalse(ClickHold.hasDispatched({}, 0));
    });

    it("is false after the release", () => {
      ClickHold.hold(new window.MouseEvent("click"), menu, 0);
      ClickHold.release();

      assert.isFalse(ClickHold.hasDispatched(menu, 0));
    });
  });

  describe("hold() and release()", () => {
    let clock, container, executeActionStub;

    // The bound element, which needs no more than an identity here.
    const menu = {};

    const dispatch = (name, event) =>
      UiEvents.handle(
        event,
        "click",
        Type.keywordList([[Type.atom("text"), Type.bitstring(name)]]),
        cid1,
      )();

    const executedNames = () =>
      executeActionStub
        .getCalls()
        .map((call) =>
          Type.atomToString(Type.mapGet(call.args[0], Type.atom("name"))),
        );

    // Stands in for a $click_outside binding.
    const holdAndClose = (event) => {
      if (!ClickHold.hasDispatched(menu, 0)) {
        ClickHold.hold(event, menu, 0);
        dispatch("close", event);
      }
    };

    const fixture = (html) => {
      container.innerHTML = html;

      return container.querySelector("#target");
    };

    const assertReleasedByClick = (target) => {
      target.click();

      assert.isNull(ClickHold.current);
      assert.deepStrictEqual(executedNames(), ["close"]);
    };

    const assertReleasedByTimer = (target) => {
      target.click();

      assert.isNotNull(ClickHold.current);
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);

      assert.isNull(ClickHold.current);
      assert.deepStrictEqual(executedNames(), ["close"]);
    };

    beforeEach(() => {
      clock = sinon.useFakeTimers({shouldClearNativeTimers: true});
      ActionQueue.entries = [];
      executeActionStub = sinon.stub(ActionRunner, "execute");

      container = document.createElement("div");
      document.body.appendChild(container);
      document.addEventListener("click", holdAndClose, true);
    });

    afterEach(() => {
      document.removeEventListener("click", holdAndClose, true);
      container.remove();

      ClickHold.release();
      ActionQueue.entries = [];
      clock.restore();
      sinon.restore();
    });

    it("releases at the end of the click, after what the click dispatches", () => {
      const button = fixture('<button id="target"></button>');
      let executedOnTheWay;

      button.addEventListener("click", (event) => dispatch("button", event));

      container.addEventListener("click", (event) => {
        dispatch("ancestor", event);
        executedOnTheWay = executedNames();
      });

      button.click();

      assert.deepStrictEqual(executedOnTheWay, []);
      assert.isNull(ClickHold.current);
      assert.deepStrictEqual(executedNames(), ["close", "button", "ancestor"]);
      assert.equal(clock.countTimers(), 0);
    });

    it("releases at the end of the click for an element that is no form control", () => {
      assertReleasedByClick(fixture('<p id="target"></p>'));
    });

    it("releases at the end of a click on a form with a field named closest", () => {
      const form = fixture('<form id="target"><input name="closest"></form>');
      hideFormProperties(form);

      assertReleasedByClick(form);
    });

    it("releases at the end of a click on the document", () => {
      document.dispatchEvent(new window.MouseEvent("click", {bubbles: true}));

      assert.isNull(ClickHold.current);
      assert.deepStrictEqual(executedNames(), ["close"]);
    });

    it("releases at the end of a click whose default was prevented", () => {
      const input = fixture('<input id="target" type="checkbox">');
      input.addEventListener("click", (event) => event.preventDefault());

      assertReleasedByClick(input);
    });

    it("waits for the timer for an input, until after its change event", () => {
      const input = fixture('<input id="target" type="checkbox">');

      input.addEventListener("change", (event) => dispatch("change", event));

      input.click();
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["close", "change"]);
    });

    it("waits for the timer for a form's button, until after the submit event", () => {
      const button = fixture('<form><button id="target"></button></form>');

      button.form.addEventListener("submit", (event) => {
        event.preventDefault();
        dispatch("submit", event);
      });

      button.click();
      assert.deepStrictEqual(executedNames(), []);

      clock.tick(0);
      assert.deepStrictEqual(executedNames(), ["close", "submit"]);
    });

    it("waits for the timer for a button that opens a popover", () => {
      assertReleasedByTimer(
        fixture('<button id="target" popovertarget="popover"></button>'),
      );
    });

    it("waits for the timer for a button that runs a command on a dialog", () => {
      assertReleasedByTimer(
        fixture(
          '<button id="target" commandfor="dialog" command="show-modal"></button>',
        ),
      );
    });

    it("waits for the timer for an element inside a label", () => {
      assertReleasedByTimer(
        fixture('<label><span id="target"></span></label>'),
      );
    });

    it("waits for the timer when the click's propagation is stopped", () => {
      const button = fixture('<button id="target"></button>');
      button.addEventListener("click", (event) => event.stopPropagation());

      assertReleasedByTimer(button);
    });

    it("isn't released by another click made while the click is on its way", () => {
      const button = fixture(
        '<button id="target"></button><button id="other"></button>',
      );

      let isHeldAfterOtherClick;

      button.addEventListener("click", () => {
        container.querySelector("#other").click();
        isHeldAfterOtherClick = ClickHold.current !== null;
      });

      button.click();

      assert.isTrue(isHeldAfterOtherClick);
      assert.isNull(ClickHold.current);
    });

    it("keeps the hold of the first click when another one comes", () => {
      const addEventListenerSpy = sinon.spy(window, "addEventListener");
      const click = new window.MouseEvent("click");

      ClickHold.hold(click, menu, 0);
      ClickHold.hold(new window.MouseEvent("click"), menu, 1);

      sinon.assert.calledOnce(addEventListenerSpy);
      assert.equal(clock.countTimers(), 1);

      // The hold is still the first click's.
      window.dispatchEvent(click);
      assert.isNull(ClickHold.current);
    });

    it("leaves no timer or listener behind when released early", () => {
      const removeEventListenerSpy = sinon.spy(window, "removeEventListener");

      ClickHold.hold(new window.MouseEvent("click"), menu, 0);
      ClickHold.release();

      assert.isNull(ClickHold.current);
      assert.equal(clock.countTimers(), 0);
      sinon.assert.calledOnceWithMatch(removeEventListenerSpy, "click");
    });

    it("lets a held dispatch start a hold of its own", () => {
      executeActionStub.onFirstCall().callsFake(() => {
        container.querySelector("#other").click();
      });

      fixture(
        '<button id="target"></button><button id="other"></button>',
      ).click();

      assert.isNull(ClickHold.current);
      assert.equal(clock.countTimers(), 0);
      assert.deepStrictEqual(executedNames(), ["close", "close"]);
    });

    it("does nothing on a release without a hold", () => {
      const removeEventListenerSpy = sinon.spy(window, "removeEventListener");

      ClickHold.release();

      sinon.assert.notCalled(removeEventListenerSpy);
    });
  });

  describe("isFlushingForm()", () => {
    it("is true only while a debounced dispatch of a submitted form runs", () => {
      const form = document.createElement("form");
      let isFlushingInDispatch;

      Debouncer.run(form, 0, 1000, () => {
        isFlushingInDispatch = ClickHold.isFlushingForm();
      });

      assert.isFalse(ClickHold.isFlushingForm());

      ClickHold.flushForm({target: form});

      assert.isTrue(isFlushingInDispatch);
      assert.isFalse(ClickHold.isFlushingForm());
    });
  });

  describe("isHolding()", () => {
    afterEach(() => {
      Debouncer.cancelAll();
      ClickHold.release();
    });

    it("is false without a hold", () => {
      assert.isFalse(ClickHold.isHolding());
    });

    it("is true from the start of a hold to its release", () => {
      ClickHold.hold(new window.MouseEvent("click"), {}, 0);
      assert.isTrue(ClickHold.isHolding());

      ClickHold.release();
      assert.isFalse(ClickHold.isHolding());
    });

    it("is false while a form is flushed during a hold, and true again after it", () => {
      const form = document.createElement("form");
      let isHoldingInFlush;

      Debouncer.run(form, 0, 1000, () => {
        isHoldingInFlush = ClickHold.isHolding();
      });

      ClickHold.hold(new window.MouseEvent("click"), {}, 0);
      ClickHold.flushForm({target: form});

      assert.isFalse(isHoldingInFlush);
      assert.isTrue(ClickHold.isHolding());
    });
  });
});
