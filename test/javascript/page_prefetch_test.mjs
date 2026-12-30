"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
  UUID_REGEX,
  waitForEventLoop,
} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import Config from "../../assets/js/config.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import Navigation from "../../assets/js/navigation.mjs";
import PageEpochs from "../../assets/js/page_epochs.mjs";
import PagePrefetch from "../../assets/js/page_prefetch.mjs";
import Type from "../../assets/js/type.mjs";

import {defineModule7Fixture} from "./support/fixtures/hologram/module_7.mjs";

defineRuntimeGlobals();
registerWebApis();
defineModule7Fixture();

const cid1 = Type.bitstring("my_component_1");
const module7 = Type.alias("Hologram.Test.Fixtures.Module7");

describe("PagePrefetch", () => {
  let originalComponentsEpoch,
    originalCount,
    originalDeadEpochs,
    originalDomEpoch,
    originalRegistryEpoch;

  // The epochs are level then, and the latest one is dead.
  const raiseInRestoredPageFirstRender = () => {
    PageEpochs.beginInRegistry();
    PageEpochs.show(PageEpochs.mount());
    PageEpochs.markDead(PageEpochs.latest());
  };

  beforeEach(() => {
    originalComponentsEpoch = PageEpochs.componentsEpoch;
    originalDeadEpochs = new Set(PageEpochs.deadEpochs);
    originalCount = Navigation.count;
    originalDomEpoch = PageEpochs.domEpoch;
    originalRegistryEpoch = PageEpochs.registryEpoch;
  });

  afterEach(() => {
    Navigation.count = originalCount;
    PageEpochs.componentsEpoch = originalComponentsEpoch;
    PageEpochs.deadEpochs = originalDeadEpochs;
    PageEpochs.domEpoch = originalDomEpoch;
    PageEpochs.registryEpoch = originalRegistryEpoch;
    PagePrefetch.pages = new Map();
  });

  describe("canPressNavigate()", () => {
    const press = {
      altKey: false,
      button: 0,
      ctrlKey: false,
      isPrimary: true,
      metaKey: false,
      shiftKey: false,
    };

    it("takes a plain press of the main button", () => {
      assert.isTrue(PagePrefetch.canPressNavigate(press));
    });

    it("rejects a second finger and another button", () => {
      assert.isFalse(
        PagePrefetch.canPressNavigate({...press, isPrimary: false}),
      );

      assert.isFalse(PagePrefetch.canPressNavigate({...press, button: 1}));
    });

    it("rejects a press with a modifier", () => {
      assert.isFalse(PagePrefetch.canPressNavigate({...press, ctrlKey: true}));
    });
  });

  it("clear()", () => {
    const pages = new Map([["dummy_map_key", {payload: null}]]);
    PagePrefetch.pages = pages;

    PagePrefetch.clear();

    // Emptied in place
    assert.strictEqual(PagePrefetch.pages, pages);
    assert.equal(pages.size, 0);
  });

  describe("handleNotPage()", () => {
    let assignStub;

    beforeEach(() => {
      assignStub = sinon.stub(BrowserLocation, "assign");
    });

    afterEach(() => assignStub.restore());

    it("leaves the app when navigate has already been confirmed", async () => {
      PagePrefetch.pages = new Map([
        [
          "dummy_map_key",
          {
            isNavigateConfirmed: true,
            isPage: true,
            navigation: Navigation.count,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.handleNotPage("dummy_map_key");

      assert.equal(PagePrefetch.pages.size, 0);

      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(assignStub, "/my-page-path");
    });

    it("waits for the store before leaving the app", async () => {
      let record;

      PagePrefetch.pages = new Map([
        [
          "dummy_map_key",
          {
            isNavigateConfirmed: true,
            isPage: true,
            navigation: Navigation.count,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
        stopped: () => false,
      };

      try {
        PagePrefetch.handleNotPage("dummy_map_key");

        await waitForEventLoop();

        sinon.assert.notCalled(assignStub);

        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(assignStub, "/my-page-path");
      } finally {
        Hologram.dataLayer = null;
      }
    });

    // Going back or forward, or another click, after the click on the link.
    it("stays in the app when a navigation was begun after the click", () => {
      PagePrefetch.pages = new Map([
        [
          "dummy_map_key",
          {
            isNavigateConfirmed: true,
            isPage: true,
            navigation: Navigation.count - 1,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.handleNotPage("dummy_map_key");

      assert.equal(PagePrefetch.pages.size, 0);
      sinon.assert.notCalled(assignStub);
    });

    // Before the click, the answer is only remembered: leaving the app on hover would take the
    // user somewhere they have not asked to go.
    it("marks the entry when navigate hasn't been confirmed", () => {
      const mapKey = "dummy_map_key";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: true,
            pagePath: "/my-page-path",
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.handleNotPage(mapKey);

      assert.equal(PagePrefetch.pages.size, 1);
      assert.isFalse(PagePrefetch.pages.get(mapKey).isPage);
      sinon.assert.notCalled(assignStub);
    });

    it("no pages map entry", () => {
      PagePrefetch.pages = new Map();

      PagePrefetch.handleNotPage("dummy_map_key");

      assert.equal(PagePrefetch.pages.size, 0);
      sinon.assert.notCalled(assignStub);
    });
  });

  describe("handleSuccess()", () => {
    let loadNewPageStub;

    beforeEach(() => {
      loadNewPageStub = sinon
        .stub(Navigation, "loadNewPage")
        .callsFake((_pagePath, _payload) => null);
    });

    afterEach(() => Navigation.loadNewPage.restore());

    it("no pages map entry", () => {
      PagePrefetch.pages = new Map();

      PagePrefetch.handleSuccess("dummy_map_key", {type: "page"});

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 0);

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("navigate has been confirmed", () => {
      PagePrefetch.pages = new Map([
        [
          "dummy_map_key",
          {
            payload: null,
            isNavigateConfirmed: true,
            navigation: Navigation.count,
            pagePath: "/my-page-path",
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.handleSuccess("dummy_map_key", {type: "page"});

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 0);

      sinon.assert.calledOnceWithExactly(loadNewPageStub, "/my-page-path", {
        type: "page",
      });
    });

    // Going back or forward, or another click, after the click on the link, while the page was
    // still being fetched.
    it("drops the page when a navigation was begun after the click", () => {
      PagePrefetch.pages = new Map([
        [
          "dummy_map_key",
          {
            payload: null,
            isNavigateConfirmed: true,
            navigation: Navigation.count - 1,
            pagePath: "/my-page-path",
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.handleSuccess("dummy_map_key", {type: "page"});

      assert.equal(PagePrefetch.pages.size, 0);
      sinon.assert.notCalled(loadNewPageStub);
    });

    it("navigate hasn't been confirmed", () => {
      const mapKey = "dummy_map_key";
      const timestamp = Date.now();

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            payload: null,
            isNavigateConfirmed: false,
            pagePath: "/my-page-path",
            timestamp: timestamp,
          },
        ],
      ]);

      PagePrefetch.handleSuccess(mapKey, {type: "page"});

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 1);
      assert.isTrue(PagePrefetch.pages.has(mapKey));

      const mapValue = PagePrefetch.pages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        payload: {type: "page"},
        isNavigateConfirmed: false,
        pagePath: "/my-page-path",
        timestamp: timestamp,
      });

      sinon.assert.notCalled(loadNewPageStub);
    });

    describe("the receipts the request claimed", () => {
      const mapKey = "dummy_map_key";

      const entry = (payload) => ({
        payload: payload,
        isNavigateConfirmed: false,
        pagePath: "/my-page-path",
        timestamp: Date.now(),
      });

      afterEach(() => App.subscriptionReceiptRegistry.releaseClaims());

      it("keep the page while the claim is held", () => {
        PagePrefetch.pages = new Map([[mapKey, entry(null)]]);

        const payload = {
          claimedSubReceipts: App.subscriptionReceiptRegistry.claim(),
          type: "page",
        };

        PagePrefetch.handleSuccess(mapKey, payload);

        assert.strictEqual(PagePrefetch.pages.get(mapKey).payload, payload);
      });

      // A prefetch made before the last mount, answering into an entry the same link made since.
      it("drop the page once the claim went with a mount", () => {
        PagePrefetch.pages = new Map([[mapKey, entry(null)]]);

        const claim = App.subscriptionReceiptRegistry.claim();
        App.subscriptionReceiptRegistry.releaseClaims();

        PagePrefetch.handleSuccess(mapKey, {
          claimedSubReceipts: claim,
          type: "page",
        });

        assert.isNull(PagePrefetch.pages.get(mapKey).payload);
      });

      // Going back or forward, or another click, after the click on the link, while the page was
      // still being fetched.
      it("let go of the claim when a navigation was begun after the click", () => {
        PagePrefetch.pages = new Map([
          [
            mapKey,
            {
              ...entry(null),
              isNavigateConfirmed: true,
              navigation: Navigation.count - 1,
            },
          ],
        ]);

        const claim = App.subscriptionReceiptRegistry.claim();

        PagePrefetch.handleSuccess(mapKey, {
          claimedSubReceipts: claim,
          type: "page",
        });

        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      });

      it("let go of the claim of the page the entry held before", () => {
        const earlierClaim = App.subscriptionReceiptRegistry.claim();

        PagePrefetch.pages = new Map([
          [mapKey, entry({claimedSubReceipts: earlierClaim, type: "page"})],
        ]);

        PagePrefetch.handleSuccess(mapKey, {
          claimedSubReceipts: App.subscriptionReceiptRegistry.claim(),
          type: "page",
        });

        assert.isFalse(
          App.subscriptionReceiptRegistry.claims.has(earlierClaim),
        );
      });
    });
  });

  describe("load()", () => {
    let clientFetchPageStub,
      eventTargetNode,
      loadNewPageStub,
      notPageCallbacks,
      successCallbacks;

    const payload = {type: "page"};

    const loadPrefetchedPageAction = Type.actionStruct({
      name: Type.atom("__load_prefetched_page__"),
      params: Type.map([[Type.atom("to"), module7]]),
      target: cid1,
    });

    const pagePath = "/hologram-test-fixtures-module7";

    beforeEach(() => {
      notPageCallbacks = [];
      successCallbacks = [];

      clientFetchPageStub = sinon
        .stub(Client, "fetchPage")
        .callsFake((successCallback, notPageCallback) => {
          successCallbacks.push(successCallback);
          notPageCallbacks.push(notPageCallback);
        });

      loadNewPageStub = sinon
        .stub(Navigation, "loadNewPage")
        .callsFake((_pagePath, _payload) => null);

      eventTargetNode = {id: "dummy_event_target_node"};
    });

    afterEach(() => {
      Client.fetchPage.restore();
      Navigation.loadNewPage.restore();
    });

    it("adds a Hologram ID to an event target DOM node that doesn't have one", () => {
      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      assert.match(eventTargetNode.__hologramId__, UUID_REGEX);
    });

    // The page is loaded afresh, so asking the server for it first would render it twice.
    it("hands the page to the browser without fetching it in a tab the server stopped serving", async () => {
      const navigating = sinon.stub(BrowserLocation, "assign");

      Hologram.dataLayer = {saved: async () => null, stopped: () => true};

      try {
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        await waitForEventLoop();

        sinon.assert.notCalled(clientFetchPageStub);
        sinon.assert.calledOnceWithExactly(navigating, pagePath);
      } finally {
        navigating.restore();
        Hologram.dataLayer = null;
      }
    });

    it("doesn't add a Hologram ID to an event target DOM node that already has one", () => {
      eventTargetNode.__hologramId__ = "dummy_hologram_id";

      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      assert.equal(eventTargetNode.__hologramId__, "dummy_hologram_id");
    });

    it("confirms navigate if page HTML hasn't been fetched yet", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            payload: null,
            isNavigateConfirmed: false,
            pagePath: pagePath,
            timestamp: Date.now(),
          },
        ],
      ]);

      // The click begins a navigation of its own, which takes over from any page on its way.
      const navigationCount = Navigation.count;

      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      assert.equal(Navigation.count, navigationCount + 1);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 1);
      assert.isTrue(PagePrefetch.pages.has(mapKey));

      const mapValue = PagePrefetch.pages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        payload: null,
        isNavigateConfirmed: true,
        navigation: navigationCount + 1,
        pagePath: pagePath,
        timestamp: mapValue.timestamp,
      });

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("loads page if page HTML has been already fetched", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            payload: payload,
            isNavigateConfirmed: false,
            pagePath: pagePath,
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 0);

      sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
    });

    // Kept rather than dropped, the entry lets the click hand the target straight to the browser
    // instead of fetching it again.
    it("hands the target to the browser when the prefetch found no page", async () => {
      const assignStub = sinon.stub(BrowserLocation, "assign");

      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: false,
            pagePath: pagePath,
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      const navigationCount = Navigation.count;

      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      assert.equal(PagePrefetch.pages.size, 0);

      // The browser takes over from any page still on its way.
      assert.equal(Navigation.count, navigationCount + 1);

      await waitForEventLoop();

      sinon.assert.calledOnceWithExactly(assignStub, pagePath);
      sinon.assert.notCalled(loadNewPageStub);

      assignStub.restore();
    });

    it("waits for the store before handing over a target the prefetch found no page for", async () => {
      const navigating = sinon.stub(BrowserLocation, "assign");
      let record;

      eventTargetNode = {__hologramId__: "dummy_hologram_id"};

      PagePrefetch.pages = new Map([
        [
          "dummy_hologram_id:/hologram-test-fixtures-module7",
          {
            isNavigateConfirmed: false,
            isPage: false,
            pagePath: pagePath,
            payload: null,
            timestamp: Date.now(),
          },
        ],
      ]);

      Hologram.dataLayer = {
        saved: () =>
          new Promise((resolve) => {
            record = resolve;
          }),
        stopped: () => false,
      };

      try {
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        await waitForEventLoop();

        sinon.assert.notCalled(navigating);

        record();
        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(navigating, pagePath);
      } finally {
        navigating.restore();
        Hologram.dataLayer = null;
      }
    });

    // A click that no pointer press came before: Enter on a focused link, a screen reader,
    // element.click().
    describe("nothing prefetched", () => {
      let assignStub;

      beforeEach(() => {
        PagePrefetch.pages = new Map();
        assignStub = sinon.stub(BrowserLocation, "assign");
      });

      afterEach(() => BrowserLocation.assign.restore());

      it("fetches the page and confirms navigate", () => {
        const navigationCount = Navigation.count;

        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        const mapKey = `${eventTargetNode.__hologramId__}:${pagePath}`;

        assert.equal(Navigation.count, navigationCount + 1);

        // Can't use assert.deepStrictEqual for Maps
        assert.instanceOf(PagePrefetch.pages, Map);
        assert.equal(PagePrefetch.pages.size, 1);
        assert.isTrue(PagePrefetch.pages.has(mapKey));

        const mapValue = PagePrefetch.pages.get(mapKey);

        assert.deepStrictEqual(mapValue, {
          isNavigateConfirmed: true,
          isPage: true,
          navigation: navigationCount + 1,
          pagePath: pagePath,
          payload: null,
          timestamp: mapValue.timestamp,
        });

        sinon.assert.calledOnceWithExactly(
          clientFetchPageStub,
          sinon.match.func,
          sinon.match.func,
          {isTakenOver: sinon.match.func, pagePath: pagePath},
        );

        sinon.assert.notCalled(loadNewPageStub);
      });

      it("loads the page once the fetch succeeds", () => {
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        successCallbacks[0](payload);

        assert.equal(PagePrefetch.pages.size, 0);

        sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
      });

      it("hands the target to the browser once the fetch finds no page", async () => {
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        notPageCallbacks[0]();

        assert.equal(PagePrefetch.pages.size, 0);

        await waitForEventLoop();

        sinon.assert.calledOnceWithExactly(assignStub, pagePath);
        sinon.assert.notCalled(loadNewPageStub);
      });

      // The page's switch of the subscriptions has the number of the first click, lower than the
      // one of the navigation in between, so the mount has to bind them.
      describe("clicked again before the fetch is answered", () => {
        const click = () =>
          PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        it("has the mount bind the subscriptions when another navigation came in between", () => {
          click();
          Navigation.begin();
          click();

          successCallbacks[0]({type: "page"});

          sinon.assert.calledOnce(clientFetchPageStub);

          sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, {
            isPrefetched: true,
            type: "page",
          });
        });

        it("has the mount bind the subscriptions after a further click with nothing in between", () => {
          click();
          Navigation.begin();
          click();
          click();

          successCallbacks[0]({type: "page"});

          sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, {
            isPrefetched: true,
            type: "page",
          });
        });

        // The press after the timeout prefetches the page, which switches no subscriptions, and
        // the first click's fetch answers before the prefetch.
        it("has the mount bind the subscriptions when the fetch answers for a newer prefetch", () => {
          click();
          Navigation.begin();

          const [firstEntry] = PagePrefetch.pages.values();
          firstEntry.timestamp -= Config.fetchPageTimeoutMs + 1;

          PagePrefetch.prefetch(loadPrefetchedPageAction, eventTargetNode);

          click();

          successCallbacks[0]({type: "page"});

          sinon.assert.calledTwice(clientFetchPageStub);

          sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, {
            isPrefetched: true,
            type: "page",
          });
        });

        it("leaves the subscriptions to the request when nothing came in between", () => {
          click();
          click();

          successCallbacks[0]({type: "page"});

          sinon.assert.calledOnce(clientFetchPageStub);

          sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, {
            type: "page",
          });
        });
      });
    });

    // A press long before the click, e.g. one dragged off the link, left a page that may be stale.
    it("fetches the page afresh and confirms navigate if the prefetch has timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: true,
            pagePath: pagePath,
            payload: payload,
            timestamp: Date.now() - Config.fetchPageTimeoutMs - 1,
          },
        ],
      ]);

      const navigationCount = Navigation.count;

      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 1);

      const mapValue = PagePrefetch.pages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        isNavigateConfirmed: true,
        isPage: true,
        navigation: navigationCount + 1,
        pagePath: pagePath,
        payload: null,
        timestamp: mapValue.timestamp,
      });

      assert.isAtMost(Math.abs(Date.now() - mapValue.timestamp), 100);

      sinon.assert.calledOnceWithExactly(
        clientFetchPageStub,
        sinon.match.func,
        sinon.match.func,
        {isTakenOver: sinon.match.func, pagePath: pagePath},
      );

      sinon.assert.notCalled(loadNewPageStub);
    });

    it("doesn't fetch the page if the prefetch hasn't timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            isNavigateConfirmed: false,
            isPage: true,
            pagePath: pagePath,
            payload: payload,
            timestamp: Date.now(),
          },
        ],
      ]);

      PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      sinon.assert.notCalled(clientFetchPageStub);
      sinon.assert.calledOnceWithExactly(loadNewPageStub, pagePath, payload);
    });

    // The click takes over from the Back or Forward, so if the link's request failed too, nothing
    // would replace the left page.
    describe("when a Back or Forward has left the page on screen", () => {
      let assignStub;

      beforeEach(() => {
        assignStub = sinon.stub(BrowserLocation, "assign");
        PageEpochs.beginInRegistry();
      });

      afterEach(() => assignStub.restore());

      it("hands the page to the browser without fetching it", async () => {
        const navigationCount = Navigation.count;

        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        // The click takes over from the Back or Forward.
        assert.equal(Navigation.count, navigationCount + 1);

        await waitForEventLoop();

        sinon.assert.notCalled(clientFetchPageStub);
        sinon.assert.notCalled(loadNewPageStub);
        sinon.assert.calledOnceWithExactly(assignStub, pagePath);
      });

      it("hands a page prefetched before to the browser", async () => {
        eventTargetNode = {__hologramId__: "dummy_hologram_id"};

        PagePrefetch.pages = new Map([
          [
            "dummy_hologram_id:/hologram-test-fixtures-module7",
            {
              isNavigateConfirmed: false,
              isPage: true,
              pagePath: pagePath,
              payload: payload,
              timestamp: Date.now(),
            },
          ],
        ]);

        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        await waitForEventLoop();

        sinon.assert.notCalled(clientFetchPageStub);
        sinon.assert.notCalled(loadNewPageStub);
        sinon.assert.calledOnceWithExactly(assignStub, pagePath);
      });
    });

    // The click takes over from the reload that waits then, so if the link's request failed too,
    // nothing would replace the dead page.
    it("hands the page to the browser after a restored page's first render raised", async () => {
      const assignStub = sinon.stub(BrowserLocation, "assign");
      raiseInRestoredPageFirstRender();

      try {
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        await waitForEventLoop();

        sinon.assert.notCalled(clientFetchPageStub);
        sinon.assert.notCalled(loadNewPageStub);
        sinon.assert.calledOnceWithExactly(assignStub, pagePath);
      } finally {
        assignStub.restore();
      }
    });

    it("fetches the page in the app when the page on screen waits for its mount", async () => {
      const assignStub = sinon.stub(BrowserLocation, "assign");
      PageEpochs.beginOnScreen();

      try {
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

        await waitForEventLoop();

        sinon.assert.calledOnce(clientFetchPageStub);
        sinon.assert.notCalled(assignStub);
      } finally {
        assignStub.restore();
      }
    });

    // The page request of a click waits for the subscriptions of the page on screen to be bound.
    describe("while the subscriptions of the page on screen are being bound", () => {
      let answerBinding,
        binding,
        fetchStub,
        instanceId,
        instanceToken,
        loadAfreshStub;

      const click = () =>
        PagePrefetch.load(loadPrefetchedPageAction, eventTargetNode);

      const endBinding = async () => {
        answerBinding({ok: true});
        await binding;
        await waitForEventLoop();
      };

      const pageRequestCount = () =>
        fetchStub.args.filter(
          ([_url, opts]) => opts?.headers?.["hologram-page-request"] === "true",
        ).length;

      beforeEach(() => {
        clientFetchPageStub.callsFake(clientFetchPageStub.wrappedMethod);
        loadAfreshStub = sinon.stub(Navigation, "loadAfresh");

        // A page request is never answered.
        fetchStub = sinon.stub(globalThis, "fetch").callsFake(
          (url) =>
            new Promise((resolve) => {
              if (url === "/hologram/subscriptions") {
                answerBinding = resolve;
              }
            }),
        );

        eventTargetNode = {__hologramId__: "dummy_hologram_id"};
        PagePrefetch.pages = new Map();
        IdentityTracker.init("1.tag-1");

        instanceId = App.instanceId;
        instanceToken = App.instanceToken;
        App.instanceId = "test-instance-id";
        App.instanceToken = "test-instance-token";

        binding = Client.bindSubscriptions(
          Math.max(PageEpochs.domEpoch, PageEpochs.registryEpoch),
        );
      });

      afterEach(() => {
        fetchStub.restore();
        loadAfreshStub.restore();
        App.instanceId = instanceId;
        App.instanceToken = instanceToken;
        PagePrefetch.pages = new Map();
        App.subscriptionReceiptRegistry.releaseClaims();

        IdentityTracker.documentPeriod = null;
        IdentityTracker.period = null;
        IdentityTracker.periods = new Set();
        IdentityTracker.tag = null;
      });

      it("fetches the page once they are bound", async () => {
        click();
        await waitForEventLoop();

        assert.equal(pageRequestCount(), 0);

        await endBinding();

        assert.equal(pageRequestCount(), 1);
      });

      it("drops the click when another navigation takes over", async () => {
        click();
        Navigation.begin();
        await endBinding();

        assert.equal(pageRequestCount(), 0);
        assert.equal(PagePrefetch.pages.size, 0);
        sinon.assert.notCalled(loadAfreshStub);
      });

      // The first click's fetch is dropped, and finds the second one's entry in its place.
      it("fetches the page once when the link is clicked again after the entry timed out", async () => {
        click();

        const [firstEntry] = PagePrefetch.pages.values();
        firstEntry.timestamp -= Config.fetchPageTimeoutMs + 1;

        click();

        const [secondEntry] = PagePrefetch.pages.values();
        assert.notStrictEqual(secondEntry, firstEntry);

        await endBinding();

        assert.equal(pageRequestCount(), 1);
        assert.deepStrictEqual([...PagePrefetch.pages.values()], [secondEntry]);
        sinon.assert.notCalled(loadAfreshStub);
      });
    });
  });

  describe("prefetch()", () => {
    let clientFetchPageDataStub,
      eventTargetNode,
      handleSuccessStub,
      successCallbacks;

    const pagePath = "/hologram-test-fixtures-module7";

    const prefetchPageAction = Type.actionStruct({
      name: Type.atom("__prefetch_page__"),
      params: Type.map([[Type.atom("to"), module7]]),
      target: cid1,
    });

    const resp = "dummy_resp";

    beforeEach(() => {
      successCallbacks = [];

      clientFetchPageDataStub = sinon
        .stub(Client, "fetchPage")
        .callsFake((successCallback) => {
          successCallbacks.push(successCallback);
        });

      handleSuccessStub = sinon
        .stub(PagePrefetch, "handleSuccess")
        .callsFake((_mapKey, _resp) => null);

      eventTargetNode = {id: "dummy_event_target_node"};
    });

    afterEach(() => {
      Client.fetchPage.restore();
      PagePrefetch.handleSuccess.restore();
    });

    it("adds a Hologram ID to an event target DOM node that doesn't have one", () => {
      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);
      assert.match(eventTargetNode.__hologramId__, UUID_REGEX);
    });

    // The page will be loaded afresh rather than from what a prefetch would bring.
    it("prefetches nothing in a tab the server stopped serving", () => {
      Hologram.dataLayer = {stopped: () => true};

      try {
        PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);
      } finally {
        Hologram.dataLayer = null;
      }

      sinon.assert.notCalled(clientFetchPageDataStub);
    });

    it("prefetches nothing when a Back or Forward has left the page on screen", () => {
      PageEpochs.beginInRegistry();

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      sinon.assert.notCalled(clientFetchPageDataStub);
    });

    it("prefetches nothing after a restored page's first render raised", () => {
      raiseInRestoredPageFirstRender();

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      sinon.assert.notCalled(clientFetchPageDataStub);
    });

    it("prefetches the page when the page on screen waits for its mount", () => {
      PageEpochs.beginOnScreen();

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      sinon.assert.calledOnce(clientFetchPageDataStub);
    });

    it("doesn't add a Hologram ID to an event target DOM node that already has one", () => {
      eventTargetNode.__hologramId__ = "dummy_hologram_id";

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      assert.equal(eventTargetNode.__hologramId__, "dummy_hologram_id");
    });

    it("prefetches the page if there is no previous prefetch in progress", () => {
      PagePrefetch.pages = new Map();

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      const mapKey = `${eventTargetNode.__hologramId__}:/hologram-test-fixtures-module7`;

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 1);
      assert.isTrue(PagePrefetch.pages.has(mapKey));

      const mapValue = PagePrefetch.pages.get(mapKey);

      assert.deepStrictEqual(mapValue, {
        isNavigateConfirmed: false,
        isPage: true,
        pagePath: pagePath,
        payload: null,
        timestamp: mapValue.timestamp,
      });

      assert.isAtMost(Math.abs(Date.now() - mapValue.timestamp), 100);

      sinon.assert.calledOnceWithExactly(
        clientFetchPageDataStub,
        successCallbacks[0],
        sinon.match.func,
        {isPrefetch: true, pagePath: pagePath},
      );

      assert.equal(successCallbacks.length, 1);

      successCallbacks[0](resp);

      sinon.assert.calledOnceWithExactly(handleSuccessStub, mapKey, resp);
    });

    it("prefetches the page if the previous prefetch has timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            dummyKey: "dummy_value",
            timestamp: Date.now() - Config.fetchPageTimeoutMs - 1,
          },
        ],
      ]);

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 1);
      assert.isTrue(PagePrefetch.pages.has(mapKey));

      const mapValue = PagePrefetch.pages.get(mapKey);

      assert.deepStrictEqual(PagePrefetch.pages.get(mapKey), {
        isNavigateConfirmed: false,
        isPage: true,
        pagePath: pagePath,
        payload: null,
        timestamp: mapValue.timestamp,
      });

      assert.isAtMost(Math.abs(Date.now() - mapValue.timestamp), 100);

      sinon.assert.calledOnceWithExactly(
        clientFetchPageDataStub,
        successCallbacks[0],
        sinon.match.func,
        {isPrefetch: true, pagePath: pagePath},
      );

      assert.equal(successCallbacks.length, 1);

      successCallbacks[0](resp);

      sinon.assert.calledOnceWithExactly(handleSuccessStub, mapKey, resp);
    });

    // It is never mounted, so what the live connection sends needn't go into it.
    it("lets go of the claim of the timed-out page it replaces", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";
      const claim = App.subscriptionReceiptRegistry.claim();

      PagePrefetch.pages = new Map([
        [
          mapKey,
          {
            payload: {claimedSubReceipts: claim, type: "page"},
            timestamp: Date.now() - Config.fetchPageTimeoutMs - 1,
          },
        ],
      ]);

      try {
        PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

        assert.isFalse(App.subscriptionReceiptRegistry.claims.has(claim));
      } finally {
        App.subscriptionReceiptRegistry.releaseClaims();
      }
    });

    it("doesn't prefetch the page if the previous prefetch is in progress and hasn't timed out", () => {
      eventTargetNode = {__hologramId__: "dummy_hologram_id"};
      const mapKey = "dummy_hologram_id:/hologram-test-fixtures-module7";

      const mapValue = {
        dummyKey: "dummy_value",
        timestamp: Date.now(),
      };

      PagePrefetch.pages = new Map([[mapKey, mapValue]]);

      PagePrefetch.prefetch(prefetchPageAction, eventTargetNode);

      // Can't use assert.deepStrictEqual for Maps
      assert.instanceOf(PagePrefetch.pages, Map);
      assert.equal(PagePrefetch.pages.size, 1);
      assert.isTrue(PagePrefetch.pages.has(mapKey));
      assert.equal(PagePrefetch.pages.get(mapKey), mapValue);

      sinon.assert.notCalled(clientFetchPageDataStub);
      sinon.assert.notCalled(handleSuccessStub);
    });
  });
});
