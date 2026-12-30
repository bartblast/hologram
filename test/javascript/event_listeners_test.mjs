"use strict";

import {
  assert,
  hideFormProperties,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import EventListeners from "../../assets/js/event_listeners.mjs";

registerWebApis();

describe("EventListeners", () => {
  describe("domEvent()", () => {
    it("attaches and detaches a DOM event listener on the target", () => {
      const target = {
        addEventListener: sinon.spy(),
        removeEventListener: sinon.spy(),
      };

      const dispatcher = sinon.spy();
      const detach = EventListeners.domEvent(target, "click", true).attach(
        dispatcher,
      );

      sinon.assert.calledOnceWithExactly(
        target.addEventListener,
        "click",
        dispatcher,
        true,
      );

      detach();

      sinon.assert.calledOnceWithExactly(
        target.removeEventListener,
        "click",
        dispatcher,
        true,
      );
    });

    it("defaults to the bubble phase", () => {
      const target = {
        addEventListener: sinon.spy(),
        removeEventListener: sinon.spy(),
      };

      EventListeners.domEvent(target, "click").attach(sinon.spy());

      sinon.assert.calledOnceWithExactly(
        target.addEventListener,
        "click",
        sinon.match.func,
        false,
      );
    });

    it("listens on a form whose fields hide its methods", () => {
      const form = document.createElement("form");

      form.innerHTML =
        '<input name="addEventListener"><input name="removeEventListener">';

      hideFormProperties(form);

      const dispatcher = sinon.spy();
      const detach = EventListeners.domEvent(form, "click").attach(dispatcher);

      form.click();
      sinon.assert.calledOnce(dispatcher);

      detach();

      form.click();
      sinon.assert.calledOnce(dispatcher);
    });

    it("keys a bubble-phase listener distinctly from a capture-phase one", () => {
      assert.notEqual(
        EventListeners.domEvent(window, "click").key,
        EventListeners.domEvent(window, "click", true).key,
      );
    });
  });

  describe("resizeObserver()", () => {
    let observers;
    let originalResizeObserver;

    beforeEach(() => {
      observers = [];
      originalResizeObserver = globalThis.ResizeObserver;

      globalThis.ResizeObserver = class {
        constructor(callback) {
          this.callback = callback;
          this.observe = sinon.spy();
          this.disconnect = sinon.spy();
          observers.push(this);
        }
      };
    });

    afterEach(() => {
      globalThis.ResizeObserver = originalResizeObserver;
    });

    it("observes the element and disconnects on detach", () => {
      const element = {};

      const detach = EventListeners.resizeObserver(element).attach(sinon.spy());
      const observer = observers[0];

      sinon.assert.calledOnceWithExactly(observer.observe, element);

      detach();

      sinon.assert.calledOnce(observer.disconnect);
    });

    it("suppresses the initial fire and dispatches the entry on later changes", () => {
      const dispatcher = sinon.spy();

      EventListeners.resizeObserver({}).attach(dispatcher);
      const observer = observers[0];
      const entry = {borderBoxSize: [{blockSize: 10, inlineSize: 20}]};

      observer.callback([entry]);
      sinon.assert.notCalled(dispatcher);

      observer.callback([entry]);
      sinon.assert.calledOnceWithExactly(dispatcher, entry);
    });
  });

  describe("scrollEdge()", () => {
    let detachers;
    let originalRaf;
    let originalCaf;
    let originalGetComputedStyle;
    let originalResizeObserver;
    let originalScrollEdge;
    let rafCallbacks;
    let rafCounter;
    let resizeObservers;

    const mockElement = (metrics = {}) => ({
      addEventListener: sinon.spy(),
      removeEventListener: sinon.spy(),
      children: [],
      clientHeight: 0,
      clientWidth: 0,
      // An empty style resolves to a top-left scroll origin.
      computedStyle: {},
      getElementsByTagName: () => [],
      scrollHeight: 0,
      scrollLeft: 0,
      scrollTop: 0,
      scrollWidth: 0,
      ...metrics,
    });

    const setElementCount = (element, count) => {
      element.getElementsByTagName = () => new Array(count);
    };

    const flushFrames = () => {
      const callbacks = [...rafCallbacks.values()];
      rafCallbacks.clear();
      callbacks.forEach((callback) => callback());
    };

    beforeEach(() => {
      detachers = [];
      rafCallbacks = new Map();
      rafCounter = 0;
      resizeObservers = [];
      originalRaf = globalThis.requestAnimationFrame;
      originalCaf = globalThis.cancelAnimationFrame;
      originalGetComputedStyle = globalThis.getComputedStyle;
      originalResizeObserver = globalThis.ResizeObserver;
      originalScrollEdge = EventListeners.scrollEdge;

      // jsdom's getComputedStyle rejects the plain-object mock elements, so each mock carries its
      // own style.
      globalThis.getComputedStyle = (element) => element.computedStyle;

      // Track every attached listener's detach so afterEach can tear them all down, keeping the
      // shared recheck registry from leaking callbacks between tests.
      EventListeners.scrollEdge = (element, edge, within) => {
        const listener = originalScrollEdge(element, edge, within);

        return {
          ...listener,
          attach: (dispatcher) => {
            const detach = listener.attach(dispatcher);
            detachers.push(detach);
            return detach;
          },
        };
      };

      globalThis.requestAnimationFrame = (callback) => {
        rafCounter += 1;
        rafCallbacks.set(rafCounter, callback);
        return rafCounter;
      };

      // Mirror the real cancelAnimationFrame: drop the callback so a cancelled frame never runs.
      globalThis.cancelAnimationFrame = sinon.spy((id) => {
        rafCallbacks.delete(id);
      });

      globalThis.ResizeObserver = class {
        constructor(callback) {
          this.callback = callback;
          this.observe = sinon.spy();
          this.unobserve = sinon.spy();
          this.disconnect = sinon.spy();
          resizeObservers.push(this);
        }
      };
    });

    afterEach(() => {
      // Detach before restoring the globals, so each teardown still runs against the mocks.
      detachers.forEach((detach) => detach());

      EventListeners.scrollEdge = originalScrollEdge;
      globalThis.requestAnimationFrame = originalRaf;
      globalThis.cancelAnimationFrame = originalCaf;
      globalThis.getComputedStyle = originalGetComputedStyle;
      globalThis.ResizeObserver = originalResizeObserver;
    });

    it("attaches a passive scroll listener and removes it on detach", () => {
      const element = mockElement();

      const detach = EventListeners.scrollEdge(element, "bottom").attach(
        sinon.spy(),
      );

      const onScroll = element.addEventListener.firstCall.args[1];

      sinon.assert.calledOnceWithExactly(
        element.addEventListener,
        "scroll",
        onScroll,
        {passive: true},
      );

      detach();

      sinon.assert.calledOnceWithExactly(
        element.removeEventListener,
        "scroll",
        onScroll,
        {passive: true},
      );
    });

    it("watches a form whose fields hide its properties", () => {
      const form = document.createElement("form");

      form.innerHTML = [
        "addEventListener",
        "children",
        "clientHeight",
        "clientWidth",
        "getElementsByTagName",
        "removeEventListener",
        "scrollHeight",
        "scrollLeft",
        "scrollTop",
        "scrollWidth",
      ]
        .map((name) => `<input name="${name}">`)
        .join("");

      form.computedStyle = {};
      hideFormProperties(form);

      for (const edge of ["bottom", "right"]) {
        const dispatcher = sinon.spy();
        const detach = EventListeners.scrollEdge(form, edge).attach(dispatcher);

        flushFrames();
        sinon.assert.calledOnceWithExactly(dispatcher, {target: form});

        form.dispatchEvent(new window.Event("scroll"));
        assert.equal(rafCallbacks.size, 1);
        flushFrames();

        detach();

        form.dispatchEvent(new window.Event("scroll"));
        assert.equal(rafCallbacks.size, 0);
      }
    });

    it("keys each edge distinctly", () => {
      const keys = ["bottom", "left", "right", "top"].map(
        (edge) => EventListeners.scrollEdge(mockElement(), edge).key,
      );

      assert.strictEqual(new Set(keys).size, 4);
    });

    it("keys each within distinctly so a changed threshold re-attaches", () => {
      // within is closed over by the attachment, so a retained (target, key) entry would keep a
      // stale threshold unless within is part of the key. Default, and two distinct distances, must
      // all key differently.
      const element = mockElement();

      const keys = [
        EventListeners.scrollEdge(element, "bottom").key,
        EventListeners.scrollEdge(element, "bottom", "100px").key,
        EventListeners.scrollEdge(element, "bottom", "200px").key,
      ];

      assert.strictEqual(new Set(keys).size, 3);
    });

    it("fires on mount on the next frame, not synchronously during attach", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 850,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);

      // attach runs inside the render's reconcile, so a synchronous mount fire would dispatch an
      // action that re-renders re-entrantly. The check is deferred to the next frame instead.
      sinon.assert.notCalled(dispatcher);

      flushFrames();

      sinon.assert.calledOnceWithExactly(dispatcher, {target: element});
    });

    it("does not fire on mount when the edge is out of range", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();

      sinon.assert.notCalled(dispatcher);
    });

    it("fires on the transition into range, not again until it leaves and re-enters", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      const onScroll = element.addEventListener.firstCall.args[1];

      flushFrames();
      sinon.assert.notCalled(dispatcher);

      element.scrollTop = 850;
      onScroll();
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      onScroll();
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      element.scrollTop = 0;
      onScroll();
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      element.scrollTop = 850;
      onScroll();
      flushFrames();
      sinon.assert.calledTwice(dispatcher);
    });

    it("coalesces multiple scroll events into one check per frame", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      const onScroll = element.addEventListener.firstCall.args[1];

      flushFrames();

      element.scrollTop = 850;
      onScroll();
      onScroll();
      onScroll();

      assert.strictEqual(rafCallbacks.size, 1);

      flushFrames();
      sinon.assert.calledOnce(dispatcher);
    });

    it("cancels a pending frame on detach", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const detach = EventListeners.scrollEdge(element, "bottom").attach(
        sinon.spy(),
      );
      const onScroll = element.addEventListener.firstCall.args[1];

      onScroll();
      detach();

      sinon.assert.calledOnceWithExactly(globalThis.cancelAnimationFrame, 1);
    });

    it("observes the container for resize and disconnects on detach", () => {
      const element = mockElement();

      const detach = EventListeners.scrollEdge(element, "bottom").attach(
        sinon.spy(),
      );

      const observer = resizeObservers[0];
      sinon.assert.calledOnceWithExactly(observer.observe, element);

      detach();

      sinon.assert.calledOnce(observer.disconnect);
    });

    it("rechecks when the container resizes", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();
      sinon.assert.notCalled(dispatcher);

      // The container grows, so the bottom edge falls within range.
      element.clientHeight = 950;
      resizeObservers[0].callback();
      flushFrames();

      sinon.assert.calledOnce(dispatcher);
    });

    it("measures the distance to each edge from the scroll metrics", () => {
      // Each metrics set leaves the bound edge 50px away, inside the default 100% range.
      const cases = [
        ["top", {clientHeight: 100, scrollTop: 50}],
        ["left", {clientWidth: 100, scrollLeft: 50}],
        ["bottom", {clientHeight: 100, scrollHeight: 1000, scrollTop: 850}],
        ["right", {clientWidth: 100, scrollWidth: 1000, scrollLeft: 850}],
      ];

      cases.forEach(([edge, metrics]) => {
        const dispatcher = sinon.spy();
        EventListeners.scrollEdge(mockElement(metrics), edge).attach(
          dispatcher,
        );
        flushFrames();
        sinon.assert.calledOnce(dispatcher);
      });
    });

    it("measures the distance to each edge from a bottom or right scroll origin", () => {
      // The browser reports the position as 0 at a bottom or right origin and negative away from
      // it. Each metrics set leaves the bound edge 50px away, inside the default 100% range.
      const bottomOrigin = {display: "flex", flexDirection: "column-reverse"};
      const rightOrigin = {direction: "rtl"};

      const cases = [
        [
          "top",
          {
            clientHeight: 100,
            computedStyle: bottomOrigin,
            scrollHeight: 1000,
            scrollTop: -850,
          },
        ],
        [
          "bottom",
          {
            clientHeight: 100,
            computedStyle: bottomOrigin,
            scrollHeight: 1000,
            scrollTop: -50,
          },
        ],
        [
          "left",
          {
            clientWidth: 100,
            computedStyle: rightOrigin,
            scrollLeft: -850,
            scrollWidth: 1000,
          },
        ],
        [
          "right",
          {
            clientWidth: 100,
            computedStyle: rightOrigin,
            scrollLeft: -50,
            scrollWidth: 1000,
          },
        ],
      ];

      cases.forEach(([edge, metrics]) => {
        const dispatcher = sinon.spy();
        EventListeners.scrollEdge(mockElement(metrics), edge).attach(
          dispatcher,
        );
        flushFrames();
        sinon.assert.calledOnce(dispatcher);
      });
    });

    it("does not fire the top edge on mount for a bottom-origin container at its origin", () => {
      // A bottom-origin container opens at its visual bottom with the position reading 0, 900px
      // from the top. Reading the position as a distance from the top would fire here.
      const element = mockElement({
        clientHeight: 100,
        computedStyle: {display: "flex", flexDirection: "column-reverse"},
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "top").attach(dispatcher);
      flushFrames();

      sinon.assert.notCalled(dispatcher);
    });

    it("does not fire the left edge on mount for a right-origin container at its origin", () => {
      // A right-origin container opens at its right edge with the position reading 0, 900px from
      // the left. Reading the position as a distance from the left would fire here.
      const element = mockElement({
        clientWidth: 100,
        computedStyle: {direction: "rtl"},
        scrollLeft: 0,
        scrollWidth: 1000,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "left").attach(dispatcher);
      flushFrames();

      sinon.assert.notCalled(dispatcher);
    });

    it("fires the bottom edge on mount for a bottom-origin container at its origin", () => {
      const element = mockElement({
        clientHeight: 100,
        computedStyle: {display: "flex", flexDirection: "column-reverse"},
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();

      sinon.assert.calledOnceWithExactly(dispatcher, {target: element});
    });

    it("re-fires the top edge each time a bottom-origin container scrolls back up to it", () => {
      const element = mockElement({
        clientHeight: 100,
        computedStyle: {display: "flex", flexDirection: "column-reverse"},
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "top").attach(dispatcher);
      const onScroll = element.addEventListener.firstCall.args[1];

      flushFrames();
      sinon.assert.notCalled(dispatcher);

      element.scrollTop = -900;
      onScroll();
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      element.scrollTop = 0;
      onScroll();
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      element.scrollTop = -900;
      onScroll();
      flushFrames();
      sinon.assert.calledTwice(dispatcher);
    });

    it("treats a pixel within as the threshold, overriding the default", () => {
      // The bottom edge is 200px away: outside the default 100px, inside within(200px).
      const metrics = {clientHeight: 100, scrollHeight: 1000, scrollTop: 700};

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(mockElement(metrics), "bottom", "200px").attach(
        dispatcher,
      );
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      const defaultDispatcher = sinon.spy();
      EventListeners.scrollEdge(mockElement(metrics), "bottom").attach(
        defaultDispatcher,
      );
      flushFrames();
      sinon.assert.notCalled(defaultDispatcher);
    });

    it("resolves a percentage within against the container", () => {
      // The bottom edge is 40px away; 50% of the 100px container is 50px, so it is within range.
      const metrics = {clientHeight: 100, scrollHeight: 1000, scrollTop: 860};

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(mockElement(metrics), "bottom", "50%").attach(
        dispatcher,
      );
      flushFrames();
      sinon.assert.calledOnce(dispatcher);
    });

    it("observes the container's children for resize", () => {
      const child1 = {};
      const child2 = {};
      const element = mockElement({children: [child1, child2]});

      EventListeners.scrollEdge(element, "bottom").attach(sinon.spy());
      const observer = resizeObservers[0];

      sinon.assert.calledWith(observer.observe, element);
      sinon.assert.calledWith(observer.observe, child1);
      sinon.assert.calledWith(observer.observe, child2);
    });

    it("re-fires while within range when the content grows", () => {
      // The bottom edge is 50px away, inside the default range, so it fires on mount.
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 150,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      // Content grows but the edge is still within range.
      element.scrollHeight = 180;
      resizeObservers[0].callback();
      flushFrames();

      sinon.assert.calledTwice(dispatcher);
    });

    it("does not re-fire while within range when the content has not grown", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 150,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      resizeObservers[0].callback();
      flushFrames();

      sinon.assert.calledOnce(dispatcher);
    });

    it("re-fires when elements are added while the content does not overflow", () => {
      // Content that does not overflow reports the container's own size as its scroll size.
      const cases = [
        ["bottom", {clientHeight: 100, scrollHeight: 100}],
        ["right", {clientWidth: 100, scrollWidth: 100}],
      ];

      cases.forEach(([edge, metrics]) => {
        const element = mockElement(metrics);
        setElementCount(element, 2);

        const dispatcher = sinon.spy();
        EventListeners.scrollEdge(element, edge).attach(dispatcher);
        flushFrames();
        sinon.assert.calledOnce(dispatcher);

        setElementCount(element, 4);
        EventListeners.recheckScrollEdges();
        flushFrames();
        sinon.assert.calledTwice(dispatcher);

        EventListeners.recheckScrollEdges();
        flushFrames();
        sinon.assert.calledTwice(dispatcher);
      });
    });

    it("does not re-fire when elements are added to overflowing content of the same size", () => {
      const element = mockElement({clientHeight: 100, scrollHeight: 150});
      setElementCount(element, 2);

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      setElementCount(element, 3);
      EventListeners.recheckScrollEdges();
      flushFrames();

      sinon.assert.calledOnce(dispatcher);
    });

    it("fires once for a spinner repeatedly added to content that does not overflow", () => {
      const element = mockElement({clientHeight: 100, scrollHeight: 100});
      setElementCount(element, 2);

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      [3, 2, 3, 2, 3, 2].forEach((count) => {
        setElementCount(element, count);
        EventListeners.recheckScrollEdges();
        flushFrames();

        sinon.assert.calledTwice(dispatcher);
      });
    });

    it("does not keep firing when a list and placeholders with more elements replace each other", () => {
      // The list overflows the container slightly, the placeholders fit in it.
      const list = {count: 3, scrollHeight: 150};
      const placeholders = {count: 6, scrollHeight: 100};

      const element = mockElement({
        clientHeight: 100,
        scrollHeight: list.scrollHeight,
      });
      setElementCount(element, list.count);

      const dispatcher = sinon.spy();
      EventListeners.scrollEdge(element, "bottom").attach(dispatcher);
      flushFrames();
      sinon.assert.calledOnce(dispatcher);

      [placeholders, list, placeholders, list].forEach((content) => {
        element.scrollHeight = content.scrollHeight;
        setElementCount(element, content.count);
        EventListeners.recheckScrollEdges();
        flushFrames();

        sinon.assert.calledTwice(dispatcher);
      });
    });

    it("re-syncs the observed children on recheckScrollEdges", () => {
      const child1 = {};
      const element = mockElement({children: [child1]});

      const detach = EventListeners.scrollEdge(element, "bottom").attach(
        sinon.spy(),
      );
      const observer = resizeObservers[0];

      const child2 = {};
      element.children = [child2];
      EventListeners.recheckScrollEdges();

      sinon.assert.calledWith(observer.observe, child2);
      sinon.assert.calledWith(observer.unobserve, child1);

      detach();
    });

    it("recomputes against the patched DOM on recheckScrollEdges", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      const detach = EventListeners.scrollEdge(element, "bottom").attach(
        dispatcher,
      );
      flushFrames();
      sinon.assert.notCalled(dispatcher);

      // A render shortens the content, bringing the bottom edge within range.
      element.scrollHeight = 150;
      EventListeners.recheckScrollEdges();
      flushFrames();

      sinon.assert.calledOnce(dispatcher);

      detach();
    });

    it("stops rechecking after detach", () => {
      const element = mockElement({
        clientHeight: 100,
        scrollHeight: 1000,
        scrollTop: 0,
      });

      const dispatcher = sinon.spy();
      const detach = EventListeners.scrollEdge(element, "bottom").attach(
        dispatcher,
      );
      detach();

      element.scrollHeight = 150;
      EventListeners.recheckScrollEdges();
      flushFrames();

      sinon.assert.notCalled(dispatcher);
    });
  });
});
