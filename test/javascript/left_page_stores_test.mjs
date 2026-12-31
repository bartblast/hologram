"use strict";

import {assert, sinon} from "./support/helpers.mjs";

import LeftPageStores from "../../assets/js/left_page_stores.mjs";

describe("LeftPageStores", () => {
  let clock, list, store;

  beforeEach(() => {
    clock = sinon.useFakeTimers();
    list = [];
    store = sinon.spy();
  });

  afterEach(() => {
    clock.restore();
  });

  describe("flush()", () => {
    it("makes the held store of the given page only, once", () => {
      const otherList = [];
      const otherStore = sinon.spy();

      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);
      LeftPageStores.request(otherList, () => null);
      LeftPageStores.request(otherList, otherStore);

      LeftPageStores.flush(list);
      sinon.assert.calledOnceWithExactly(store, false);
      sinon.assert.notCalled(otherStore);

      clock.tick(1000);
      sinon.assert.calledOnce(store);
      sinon.assert.calledOnce(otherStore);
    });

    it("does nothing for a page with no held store", () => {
      LeftPageStores.request(list, store);

      LeftPageStores.flush(list);
      LeftPageStores.flush([]);

      sinon.assert.calledOnce(store);
    });
  });

  describe("listen()", () => {
    let documentStub,
      freeze,
      hideDocument,
      hideTab,
      showTab,
      visibilityStub,
      windowStub;

    beforeEach(() => {
      documentStub = sinon.stub(document, "addEventListener");
      windowStub = sinon.stub(window, "addEventListener");
      visibilityStub = sinon.stub(document, "visibilityState");

      LeftPageStores.listen();

      sinon.assert.calledOnceWithExactly(
        windowStub,
        "pagehide",
        sinon.match.func,
      );

      assert.deepStrictEqual(
        documentStub.args.map(([name]) => name),
        ["freeze", "visibilitychange"],
      );

      hideDocument = windowStub.firstCall.args[1];
      freeze = documentStub.firstCall.args[1];

      const changeVisibility = (state) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        visibilityStub.value(state);
        documentStub.secondCall.args[1]();
      };

      hideTab = () => changeVisibility("hidden");
      showTab = () => changeVisibility("visible");
    });

    afterEach(() => {
      documentStub.restore();
      windowStub.restore();
      visibilityStub.restore();
    });

    it("makes the held store of each page before the listener returns when the document is left", () => {
      const otherList = [];
      const otherStore = sinon.spy();

      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);
      LeftPageStores.request(otherList, () => null);
      LeftPageStores.request(otherList, otherStore);

      hideDocument();

      sinon.assert.calledOnceWithExactly(store, true);
      sinon.assert.calledOnceWithExactly(otherStore, true);
    });

    it("makes the held stores before the listener returns when the document is frozen", () => {
      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);

      freeze();

      sinon.assert.calledOnceWithExactly(store, true);
    });

    it("makes a forced store again when the window ends, if the document lives on", () => {
      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);

      hideDocument();
      clock.tick(1000);
      assert.deepStrictEqual(store.args, [[true], [false]]);

      clock.tick(10_000);
      sinon.assert.calledTwice(store);
    });

    it("doesn't make a forced store again when the tab is then hidden or frozen", () => {
      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);

      hideDocument();
      hideTab();
      freeze();

      sinon.assert.calledOnceWithExactly(store, true);
    });

    it("makes a store that replaced a forced one when the tab is then hidden or frozen", () => {
      const frozenStore = sinon.spy();
      const hiddenStore = sinon.spy();

      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);
      hideDocument();

      LeftPageStores.request(list, frozenStore);
      freeze();
      sinon.assert.calledOnceWithExactly(frozenStore, true);

      LeftPageStores.request(list, hiddenStore);
      hideTab();
      sinon.assert.calledOnceWithExactly(hiddenStore, false);
    });

    it("leaves a forced store to flush(), which makes it for good", () => {
      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);

      hideDocument();
      LeftPageStores.flush(list);
      assert.deepStrictEqual(store.args, [[true], [false]]);

      clock.tick(1000);
      sinon.assert.calledTwice(store);
    });

    it("makes the held stores when the tab is hidden", () => {
      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);

      hideTab();

      sinon.assert.calledOnceWithExactly(store, false);
    });

    it("leaves the held stores to their timers when the tab is shown", () => {
      LeftPageStores.request(list, () => null);
      LeftPageStores.request(list, store);

      showTab();
      sinon.assert.notCalled(store);

      clock.tick(1000);
      sinon.assert.calledOnceWithExactly(store, false);
    });

    it("holds a store asked for after a flush until the window ends", () => {
      LeftPageStores.request(list, () => null);
      hideTab();

      LeftPageStores.request(list, store);
      sinon.assert.notCalled(store);

      clock.tick(1000);
      sinon.assert.calledOnce(store);
    });
  });

  describe("request()", () => {
    it("makes the first store at once", () => {
      LeftPageStores.request(list, store);

      sinon.assert.calledOnceWithExactly(store, false);
    });

    it("makes one store a second when asked for many, the last one included", () => {
      const madeStores = [];

      for (let index = 0; index < 25; index++) {
        LeftPageStores.request(list, () => madeStores.push([index, clock.now]));

        clock.tick(100);
      }

      clock.tick(10_000);

      assert.deepStrictEqual(madeStores, [
        [0, 0],
        [9, 1000],
        [19, 2000],
        [24, 3000],
      ]);

      assert.equal(LeftPageStores.windows.size, 0);
      assert.equal(clock.countTimers(), 0);
    });

    it("makes a store at once again after a second with none", () => {
      LeftPageStores.request(list, () => null);
      clock.tick(1000);

      LeftPageStores.request(list, store);

      sinon.assert.calledOnce(store);
    });

    it("goes by the clock when the window's timer is late, and drops that timer", () => {
      const heldStore = sinon.spy();

      LeftPageStores.request(list, () => null);
      clock.tick(500);

      // The timer set above has 500 ms left, though the window is over.
      // Sinon can't stub a method of the fake clock's performance object.
      const now = performance.now;
      performance.now = () => 1000;

      try {
        LeftPageStores.request(list, store);
        sinon.assert.calledOnceWithExactly(store, false);

        LeftPageStores.request(list, heldStore);
        clock.tick(999);
        sinon.assert.notCalled(heldStore);

        clock.tick(1);
        sinon.assert.calledOnceWithExactly(heldStore, false);
      } finally {
        performance.now = now;
      }
    });

    it("limits each page on its own", () => {
      LeftPageStores.request([], () => null);
      LeftPageStores.request([], store);

      sinon.assert.calledOnce(store);
    });
  });
});
