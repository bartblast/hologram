"use strict";

import {
  assert,
  defineRuntimeGlobals,
  ownUrl,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import BackForward from "../../assets/js/back_forward.mjs";
import Client from "../../assets/js/client.mjs";
import Hologram from "../../assets/js/hologram.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("BackForward", () => {
  // The page a test starts with stands under the address bar's URL.
  beforeEach(() => {
    BackForward.isPageAtLocation = true;
    BackForward.isPopstateComing = false;
    BackForward.pageUrl = ownUrl();
  });

  afterEach(() => {
    BackForward.isPageAtLocation = false;
    BackForward.isPopstateComing = false;
    BackForward.pageUrl = null;
  });

  describe("initHistoryId()", () => {
    let consoleErrorStub,
      fetchStub,
      getEntriesByTypeStub,
      originalHistoryId,
      reloadStub;

    beforeEach(() => {
      originalHistoryId = BackForward.historyId;

      // A reload of the entry, unless a test says otherwise.
      getEntriesByTypeStub = sinon.stub(performance, "getEntriesByType");
      stubNavigationType("reload");

      consoleErrorStub = sinon.stub(console, "error");
      fetchStub = sinon.stub(Client, "fetchPageDigest");
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      history.replaceState(null, null);
    });

    afterEach(() => {
      getEntriesByTypeStub.restore();
      reloadStub.restore();
      fetchStub.restore();
      consoleErrorStub.restore();
      sessionStorage.clear();
      delete globalThis.navigation;
      history.replaceState(null, null);
      Hologram.bootState = "pending";
      BackForward.historyId = originalHistoryId;
      BackForward.untaggedEntries = new Map();
      Hologram.domEpoch = 0;
      Hologram.registryEpoch = 0;
    });

    // The browser is on the entry the document was loaded for, unless a test says otherwise.
    const documentEntry = (fields) => ({
      address: window.location.pathname,
      hasLeftEntry: false,
      isMoveHandled: false,
      key: "key-init-document",
      pathname: window.location.pathname,
      state: null,
      ...fields,
    });

    // As an earlier document that started on another entry listed it.
    const listEntry = (pageId, address = window.location.pathname) => {
      sessionStorage.setItem(
        "hologram_untagged_entries",
        JSON.stringify({
          "key-init-document": {address: address, pageId: pageId},
        }),
      );

      BackForward.loadUntaggedEntries();
    };

    const storedList = () =>
      JSON.parse(sessionStorage.getItem("hologram_untagged_entries"));

    const stubCurrentEntry = (key) => {
      globalThis.navigation = {currentEntry: {key: key}};
    };

    const stubNavigationType = (type) =>
      getEntriesByTypeStub.withArgs("navigation").returns([{type}]);

    it("takes the id of the entry the document was loaded for", () => {
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(
        documentEntry({state: "history-init-document-1"}),
      );

      assert.equal(BackForward.historyId, "history-init-document-1");
      assert.isNull(history.state);
    });

    it("tags the entry the document was loaded for with a new id when it has none", () => {
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(history.state, BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    // A script's push or a jump to a #fragment before the runtime started.
    it("tags the entry the browser went to with the id of the document's entry", () => {
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-document-2"}),
      );

      assert.equal(BackForward.historyId, "history-init-document-2");
      assert.equal(history.state, "history-init-document-2");
      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    it("gives the page a new id when the id of the document's entry isn't known, tags the entry the browser went to with it, and lists the document's entry", () => {
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

      const pageId = BackForward.historyId;
      const untaggedEntry = {address: window.location.pathname, pageId: pageId};

      assert.match(pageId, /^hologram-/);
      assert.equal(history.state, pageId);

      assert.deepStrictEqual(
        BackForward.untaggedEntries.get("key-init-document"),
        untaggedEntry,
      );

      assert.deepStrictEqual(storedList(), {
        "key-init-document": untaggedEntry,
      });
    });

    it("leaves an entry a script pushed with state of its own", () => {
      const scriptState = {scriptState: "init"};
      history.replaceState(scriptState, null);
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-document-3"}),
      );

      assert.deepStrictEqual(history.state, scriptState);
    });

    it("leaves the entry the browser went to when the move is handled as a Back or Forward", () => {
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, isMoveHandled: true}),
      );

      assert.isNull(history.state);
      assert.match(BackForward.historyId, /^hologram-/);

      assert.deepStrictEqual(
        BackForward.untaggedEntries.get("key-init-document"),
        {address: window.location.pathname, pageId: BackForward.historyId},
      );
    });

    it("gives the page no id when the id of the document's entry isn't known and the browser has no key for it", () => {
      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, isMoveHandled: true, key: null}),
      );

      assert.isNull(BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    // A reload of the entry, or a Back or Forward to it from a later document, which restores the
    // copy under the id (see Hologram.isDocumentSnapshotRestorable).
    it("takes the id an earlier document gave the page of a listed entry, tags the entry with it, and drops the entry from the list", () => {
      listEntry("history-init-page-1");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.equal(BackForward.historyId, "history-init-page-1");
      assert.equal(history.state, "history-init-page-1");
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    it("keeps a listed entry the browser left again before the runtime started, and tags the entry the browser went to with the entry's id", () => {
      listEntry("history-init-page-2");
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

      assert.equal(BackForward.historyId, "history-init-page-2");
      assert.equal(history.state, "history-init-page-2");

      assert.deepStrictEqual(storedList(), {
        "key-init-document": {
          pageId: "history-init-page-2",
          address: window.location.pathname,
        },
      });
    });

    it("takes the id an earlier document gave the page of a listed entry when the document was loaded by Back or Forward", () => {
      stubNavigationType("back_forward");
      listEntry("history-init-page-6");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.equal(BackForward.historyId, "history-init-page-6");
      assert.equal(history.state, "history-init-page-6");
      assert.isNull(storedList());
    });

    // A navigation that replaced the entry, as location.replace does, kept its key and its path for
    // another page, like the same path with another query string.
    it("drops a listed entry with the same path when a navigation replaced it with the document", () => {
      stubNavigationType("navigate");
      listEntry("history-init-page-7");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(history.state, BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // A reload the server redirected to another query string kept the entry's key and path for
    // another page.
    it("drops a listed entry whose query string is no longer the one it was listed with", () => {
      listEntry("history-init-page-8");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(
        documentEntry({address: `${window.location.pathname}?page=2`}),
      );

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // A navigation that replaced the entry, as location.replace does, kept its key for another
    // page.
    it("drops a listed entry whose path is no longer the one it was listed with", () => {
      listEntry("history-init-page-3", "/other-path");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry());

      assert.match(BackForward.historyId, /^hologram-/);
      assert.equal(history.state, BackForward.historyId);
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    // The entry kept the id of the page the tab showed on it earlier, before a later document
    // listed it with a newer one.
    it("takes the listed id over an older id the entry carries, tags the entry with it, and drops the entry from the list", () => {
      history.replaceState("history-init-old-4", null);
      listEntry("history-init-page-4");
      stubCurrentEntry("key-init-document");

      BackForward.initHistoryId(documentEntry({state: "history-init-old-4"}));

      assert.equal(BackForward.historyId, "history-init-page-4");
      assert.equal(history.state, "history-init-page-4");
      assert.equal(BackForward.untaggedEntries.size, 0);
      assert.isNull(storedList());
    });

    it("takes the listed id over an older id the entry carries, and keeps the entry listed when the browser left it again before the runtime started", () => {
      listEntry("history-init-page-5");
      stubCurrentEntry("key-init-other");

      BackForward.initHistoryId(
        documentEntry({hasLeftEntry: true, state: "history-init-old-5"}),
      );

      assert.equal(BackForward.historyId, "history-init-page-5");
      assert.equal(history.state, "history-init-page-5");

      assert.deepStrictEqual(storedList(), {
        "key-init-document": {
          pageId: "history-init-page-5",
          address: window.location.pathname,
        },
      });
    });

    describe("page on the entry the browser went to before the runtime started", () => {
      beforeEach(() => {
        Hologram.bootState = "rendered";
      });

      const goBackAndForward = async (documentState) => {
        stubCurrentEntry("key-init-document");
        await Hologram.handlePopstateEvent({state: documentState});

        stubCurrentEntry("key-init-other");
        await Hologram.handlePopstateEvent({state: history.state});
      };

      // The visitor typed on the document's entry, which the browser went back to, then went
      // forward again. Neither move is to another page, so nothing is rendered over the typing.
      it("stays as it is on Back to the document's entry and Forward again, when the entry's id is known", async () => {
        stubCurrentEntry("key-init-other");

        BackForward.initHistoryId(
          documentEntry({hasLeftEntry: true, state: "history-init-document-4"}),
        );

        await goBackAndForward("history-init-document-4");

        assert.equal(BackForward.historyId, "history-init-document-4");
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      it("stays as it is on Back to the document's entry and Forward again, when the entry's id isn't known", async () => {
        stubCurrentEntry("key-init-other");

        BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

        const pageId = BackForward.historyId;

        await goBackAndForward(null);

        assert.equal(BackForward.historyId, pageId);
        assert.equal(BackForward.untaggedEntries.size, 0);
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });

      // The list is kept in memory too, which the return reads.
      it("stays as it is on Back to the document's entry and Forward again, where storage is denied", async () => {
        const setItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "setItem")
          .throws(new Error("denied"));

        try {
          stubCurrentEntry("key-init-other");

          BackForward.initHistoryId(documentEntry({hasLeftEntry: true}));

          const pageId = BackForward.historyId;

          await goBackAndForward(null);

          assert.equal(BackForward.historyId, pageId);
          assert.equal(history.state, pageId);
          assert.equal(BackForward.untaggedEntries.size, 0);
          assert.equal(Hologram.registryEpoch, 0);
          sinon.assert.notCalled(fetchStub);
          sinon.assert.notCalled(reloadStub);
        } finally {
          setItemStub.restore();
        }
      });

      // The listed entry was reloaded, which renders the page afresh, and the browser then went
      // forward to the entry the earlier document's page ended up on, which has the same id.
      it("stays as it is on Forward after a reload of the listed entry", async () => {
        listEntry("history-init-page-6");
        stubCurrentEntry("key-init-document");

        BackForward.initHistoryId(documentEntry());

        stubCurrentEntry("key-init-other");
        await Hologram.handlePopstateEvent({state: "history-init-page-6"});

        assert.equal(BackForward.historyId, "history-init-page-6");
        assert.equal(Hologram.registryEpoch, 0);
        sinon.assert.notCalled(fetchStub);
        sinon.assert.notCalled(reloadStub);
      });
    });
  });

  describe("isBackForwardLoad()", () => {
    let getEntriesByTypeStub;
    let originalNavigation;
    let originalPerformanceNavigation;

    const restoreOwnProperty = (object, key, original) => {
      if (original === undefined) {
        delete object[key];
      } else {
        Object.defineProperty(object, key, original);
      }
    };

    const stubNavigationType = (type) =>
      getEntriesByTypeStub.withArgs("navigation").returns([{type}]);

    beforeEach(() => {
      originalNavigation = Object.getOwnPropertyDescriptor(
        performance,
        "navigation",
      );

      originalPerformanceNavigation = Object.getOwnPropertyDescriptor(
        globalThis,
        "PerformanceNavigation",
      );

      getEntriesByTypeStub = sinon
        .stub(performance, "getEntriesByType")
        .returns([]);

      globalThis.PerformanceNavigation = {TYPE_BACK_FORWARD: 2};
    });

    afterEach(() => {
      getEntriesByTypeStub.restore();
      restoreOwnProperty(performance, "navigation", originalNavigation);

      restoreOwnProperty(
        globalThis,
        "PerformanceNavigation",
        originalPerformanceNavigation,
      );
    });

    it("is true for a document loaded by Back or Forward", () => {
      stubNavigationType("back_forward");
      assert.isTrue(BackForward.isBackForwardLoad());
    });

    // A link or location.assign() to the URL the tab already shows keeps the entry and its state.
    it("is false for a document loaded by a navigation", () => {
      stubNavigationType("navigate");
      assert.isFalse(BackForward.isBackForwardLoad());
    });

    it("is false for a reloaded document", () => {
      stubNavigationType("reload");
      assert.isFalse(BackForward.isBackForwardLoad());
    });

    it("goes by the navigation entry over the deprecated API", () => {
      stubNavigationType("navigate");
      performance.navigation = {type: 2};

      assert.isFalse(BackForward.isBackForwardLoad());
    });

    describe("with no navigation entry", () => {
      it("is true when the deprecated API records Back or Forward", () => {
        performance.navigation = {type: 2};
        assert.isTrue(BackForward.isBackForwardLoad());
      });

      it("is false when the deprecated API records another type", () => {
        performance.navigation = {type: 0};
        assert.isFalse(BackForward.isBackForwardLoad());
      });

      it("is false when nothing records it", () => {
        assert.isFalse(BackForward.isBackForwardLoad());
      });
    });
  });

  describe("listenForEntryChange()", () => {
    let listener;

    beforeEach(() => {
      globalThis.navigation = {
        addEventListener: sinon.spy((_eventName, callback) => {
          listener = callback;
        }),
      };

      BackForward.pageUrl = "/url-before-the-change";
    });

    afterEach(() => {
      delete globalThis.navigation;
    });

    it("listens for changes of the entry", () => {
      BackForward.listenForEntryChange();

      sinon.assert.calledOnceWithExactly(
        globalThis.navigation.addEventListener,
        "currententrychange",
        listener,
      );
    });

    it("takes the address bar's URL on a push", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "push"});

      assert.equal(BackForward.pageUrl, ownUrl());
    });

    it("takes the address bar's URL on a replace", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "replace"});

      assert.equal(BackForward.pageUrl, ownUrl());
    });

    // The page on screen is the one being left then.
    it("keeps the page's URL when the browser goes back or forward", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "traverse"});

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });

    it("keeps the page's URL on a replace while the browser is on another page's entry", () => {
      BackForward.isPageAtLocation = false;

      BackForward.listenForEntryChange();
      listener({navigationType: "replace"});

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });

    // A popstate listener of the app's that runs before Hologram's can change the entry's URL.
    it("keeps the page's URL on a replace between a Back or Forward and its popstate", () => {
      BackForward.listenForEntryChange();
      listener({navigationType: "traverse"});
      listener({navigationType: "replace"});

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });

    it("takes the address bar's URL again once the popstate has come", async () => {
      const originalHistoryId = BackForward.historyId;
      Hologram.bootState = "rendered";
      BackForward.historyId = "history-entry-change";

      try {
        BackForward.listenForEntryChange();
        listener({navigationType: "traverse"});

        // The page stays, as the entry has its id.
        await Hologram.handlePopstateEvent({state: "history-entry-change"});

        BackForward.pageUrl = "/url-before-the-change";
        listener({navigationType: "replace"});

        assert.equal(BackForward.pageUrl, ownUrl());
      } finally {
        Hologram.bootState = "pending";
        BackForward.historyId = originalHistoryId;
      }
    });

    it("does nothing in a browser without the Navigation API", () => {
      delete globalThis.navigation;

      BackForward.listenForEntryChange();

      assert.equal(BackForward.pageUrl, "/url-before-the-change");
    });
  });

  describe("listenForPagehide()", () => {
    let addEventListenerStub;

    beforeEach(() => {
      addEventListenerStub = sinon.stub(window, "addEventListener");
      BackForward.untaggedEntriesMayBeStale = false;
    });

    afterEach(() => {
      addEventListenerStub.restore();
      BackForward.untaggedEntriesMayBeStale = false;
    });

    it("marks the list of untagged entries as maybe stale once the page is hidden", () => {
      BackForward.listenForPagehide();

      sinon.assert.calledOnceWithExactly(
        addEventListenerStub,
        "pagehide",
        sinon.match.func,
      );

      assert.isFalse(BackForward.untaggedEntriesMayBeStale);

      addEventListenerStub.firstCall.args[1]();

      assert.isTrue(BackForward.untaggedEntriesMayBeStale);
    });
  });

  describe("loadUntaggedEntries()", () => {
    afterEach(() => {
      sessionStorage.clear();
      BackForward.untaggedEntries = new Map();
    });

    it("reads the list from session storage", () => {
      sessionStorage.setItem(
        "hologram_untagged_entries",
        JSON.stringify({
          "key-load-1": {address: "/a", pageId: "history-load-1"},
        }),
      );

      BackForward.loadUntaggedEntries();

      assert.deepStrictEqual(
        BackForward.untaggedEntries,
        new Map([["key-load-1", {address: "/a", pageId: "history-load-1"}]]),
      );
    });

    it("holds none when nothing is stored", () => {
      BackForward.untaggedEntries = new Map([["key-load-2", {}]]);

      BackForward.loadUntaggedEntries();

      assert.equal(BackForward.untaggedEntries.size, 0);
    });

    it("holds none where storage is denied", () => {
      const getItemStub = sinon
        .stub(Object.getPrototypeOf(sessionStorage), "getItem")
        .throws(new Error("denied"));

      try {
        BackForward.loadUntaggedEntries();
      } finally {
        getItemStub.restore();
      }

      assert.equal(BackForward.untaggedEntries.size, 0);
    });
  });

  // The browser records the reload as a plain one, whose document renders the page afresh.
  describe("reloadHistoryEntry() and wasReloadedForHistoryEntry()", () => {
    let originalState, originalUrl, reloadStub;

    beforeEach(() => {
      originalState = history.state;
      originalUrl = window.location.href;
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      sessionStorage.clear();
    });

    afterEach(() => {
      reloadStub.restore();
      history.replaceState(originalState, null, originalUrl);
      sessionStorage.clear();
    });

    it("tells the next document, once, that it was reloaded into this entry", () => {
      history.replaceState("entry-1", null);

      BackForward.reloadHistoryEntry();

      sinon.assert.calledOnce(reloadStub);
      assert.isTrue(BackForward.wasReloadedForHistoryEntry());
      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    it("doesn't count for another entry", () => {
      history.replaceState("entry-1", null);
      BackForward.reloadHistoryEntry();

      history.replaceState("entry-2", null);

      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    // App code can push entries of its own with the id of the page's.
    it("doesn't count under another URL", () => {
      history.replaceState("entry-1", null, "/page-1");
      BackForward.reloadHistoryEntry();

      history.replaceState("entry-1", null, "/page-2");

      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    it("doesn't count under another query string", () => {
      history.replaceState("entry-1", null, "/page?tab=1");
      BackForward.reloadHistoryEntry();

      history.replaceState("entry-1", null, "/page?tab=2");

      assert.isFalse(BackForward.wasReloadedForHistoryEntry());
    });

    it("notes nothing for an entry with no id", () => {
      history.replaceState(null, null);

      BackForward.reloadHistoryEntry();

      sinon.assert.calledOnce(reloadStub);
      assert.isNull(sessionStorage.getItem("hologram_history_reload"));
    });

    it("still reloads when storage is refused", () => {
      history.replaceState("entry-1", null);

      const setItemStub = sinon
        .stub(window.Storage.prototype, "setItem")
        .throws(new Error("refused"));

      try {
        BackForward.reloadHistoryEntry();
      } finally {
        setItemStub.restore();
      }

      sinon.assert.calledOnce(reloadStub);
    });
  });

  describe("takeOverPopstates()", () => {
    let getEntriesByTypeStub, reloadStub, removeEventListenerStub;

    beforeEach(() => {
      Hologram.bootState = "pending";
      reloadStub = sinon.stub(Hologram, "reloadBrowserLocation");
      removeEventListenerStub = sinon.stub(window, "removeEventListener");

      // The load's record, which a reloaded document or one loaded by Back or Forward is checked
      // against, unless a test gives one.
      getEntriesByTypeStub = sinon
        .stub(performance, "getEntriesByType")
        .returns([]);

      history.replaceState("history-current-entry", null);
    });

    afterEach(() => {
      sinon.restore();
      delete globalThis.navigation;
      delete globalThis.Hologram._documentEntry;
      delete globalThis.Hologram._pendingPopstate;
      delete globalThis.Hologram._recordPopstate;
      Hologram.bootState = "pending";
      Hologram.bootStateWaiters = [];
      history.replaceState(null, null);
      sessionStorage.removeItem("hologram_reload_note");
    });

    const documentUrl = () =>
      new URL("/my-document-path?a=1", window.location.href).href;

    // The shell recorded the entry the document was loaded for, unless a test says otherwise, and
    // a popstate with the entry the browser is on as the one it went to, unless the test gives one.
    const recordShell = (pendingPopstate, documentEntry = {}) => {
      const recordPopstate = () => null;

      if (pendingPopstate !== null) {
        pendingPopstate.href ??= window.location.href;
        pendingPopstate.key ??= null;
      }

      globalThis.Hologram._documentEntry = {
        href: documentUrl(),
        key: "key-document-entry",
        pathname: "/my-document-path",
        state: "history-document-entry",
        ...documentEntry,
      };

      globalThis.Hologram._pendingPopstate = pendingPopstate;
      globalThis.Hologram._recordPopstate = recordPopstate;

      return recordPopstate;
    };

    const stubLoad = (type, url = documentUrl()) => {
      getEntriesByTypeStub
        .withArgs("navigation")
        .returns([{name: url, type: type}]);
    };

    it("returns the entry the shell recorded and stops the shell's recording", () => {
      const recordPopstate = recordShell(null);

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      sinon.assert.calledOnceWithExactly(
        removeEventListenerStub,
        "popstate",
        recordPopstate,
      );

      assert.notProperty(globalThis.Hologram, "_documentEntry");
      assert.notProperty(globalThis.Hologram, "_pendingPopstate");
      assert.notProperty(globalThis.Hologram, "_recordPopstate");
      assert.deepStrictEqual(Hologram.bootStateWaiters, []);
    });

    // A popstate in a document loaded from history, before the runtime listens, has taken the
    // browser off the entry the document was loaded for.
    it("handles the recorded popstate once the start settles, and returns the entry the document was loaded for", async () => {
      recordShell({state: "history-current-entry"});

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: true,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      assert.equal(Hologram.bootStateWaiters.length, 1);
      sinon.assert.notCalled(reloadStub);

      // A failed start is the settled state whose handling needs nothing else stubbed.
      Hologram.bootStateWaiters[0]("failed");
      await waitForEventLoop();

      sinon.assert.calledOnce(reloadStub);
    });

    // A script pushed an entry after the press, before the runtime listened. The press is the
    // script's to follow up, and handling it would show the entry it went to under the pushed one's
    // address.
    it("leaves the recorded popstate when the browser is no longer at the address it went to", () => {
      recordShell({
        href: new URL("/my-pressed-path", window.location.href).href,
        state: "history-pressed-entry",
      });

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: false,
        key: null,
        pathname: "/my-document-path",
        state: "history-document-entry",
      });

      assert.deepStrictEqual(Hologram.bootStateWaiters, []);
    });

    // The document's entry had no id, so it is known only as the one the browser left.
    it("returns no id when a popstate was recorded and the document's entry had none", () => {
      recordShell({state: "history-current-entry"}, {state: null});

      assert.isNull(BackForward.takeOverPopstates().state);
    });

    // A link to a #fragment of a freshly loaded page, followed before the runtime listened. The
    // page stays on screen, and the entry the browser is on is its own.
    it("returns the current entry as not left when a freshly loaded page jumped to a fragment of its address", () => {
      const documentHref = new URL(window.location.href);
      documentHref.hash = "my-section";

      history.replaceState(null, null);

      recordShell(
        {state: null},
        {
          href: documentHref.href,
          key: null,
          pathname: window.location.pathname,
          state: null,
        },
      );

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: window.location.pathname,
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: window.location.pathname,
        state: null,
      });
    });

    it("returns the entry as left when a freshly loaded page moved to an entry with no state at another address", () => {
      history.replaceState(null, null);

      recordShell({state: null}, {key: null, state: null});

      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: "/my-document-path?a=1",
        hasLeftEntry: true,
        isMoveHandled: true,
        key: null,
        pathname: "/my-document-path",
        state: null,
      });
    });

    it("returns the current entry when there is no shell", () => {
      assert.deepStrictEqual(BackForward.takeOverPopstates(), {
        address: window.location.pathname,
        hasLeftEntry: false,
        isMoveHandled: false,
        key: null,
        pathname: window.location.pathname,
        state: "history-current-entry",
      });

      assert.deepStrictEqual(Hologram.bootStateWaiters, []);
    });

    // The browser names the entry it loaded the document for, and entries are told apart by key.
    describe("where the browser has the Navigation API", () => {
      let handlePopstateEventStub;

      beforeEach(() => {
        handlePopstateEventStub = sinon.stub(Hologram, "handlePopstateEvent");
        stubLoad("back_forward");
      });

      afterEach(() => {
        sessionStorage.removeItem("hologram_untagged_entries");
        BackForward.untaggedEntries = new Map();
      });

      // The tab's history holds 3 entries unless a test says otherwise, and the document was
      // loaded for the middle one.
      const stubNavigation = (currentEntry, entryCount = 3) => {
        globalThis.navigation = {
          activation: {
            entry: {index: 1, key: "key-document-entry", url: documentUrl()},
          },
          currentEntry: {url: window.location.href, ...currentEntry},
          entries: () => Array(entryCount).fill({}),
        };
      };

      // replaceState keeps the entry's key, so a rewritten address is still the document's entry.
      it("takes the entry the browser is on when it is the document's own, and leaves the recorded popstate", () => {
        recordShell({state: "history-other-entry"});
        stubNavigation({index: 1, key: "key-document-entry"});

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: false,
          isMoveHandled: false,
          key: "key-document-entry",
          pathname: window.location.pathname,
          state: "history-current-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      it("takes the shell's record when it is of the document's entry, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate);
        stubNavigation({index: 0, key: "key-current-entry"});

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: "key-document-entry",
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      it("handles the recorded popstate with the state app code gave the entry after the press", () => {
        recordShell({state: "history-current-entry"});
        stubNavigation({index: 0, key: "key-current-entry"});
        history.replaceState("app-state", null);

        BackForward.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          href: window.location.href,
          key: null,
          state: "app-state",
        });
      });

      it("leaves the recorded popstate when the browser is no longer on the entry it went to", () => {
        recordShell({key: "key-pressed-entry", state: "history-pressed-entry"});
        stubNavigation({index: 0, key: "key-current-entry"});

        assert.isFalse(BackForward.takeOverPopstates().isMoveHandled);
        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // The shell ran once the browser was on another entry.
      it("returns no id when the shell recorded another entry, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate, {
          key: "key-other-entry",
          pathname: window.location.pathname,
        });

        stubNavigation({index: 0, key: "key-current-entry"});

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: "key-document-entry",
          pathname: "/my-document-path",
          state: null,
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      describe("address of the document's entry the browser left", () => {
        let consoleErrorStub, originalHistoryId, originalHref, originalPagePath;

        beforeEach(() => {
          consoleErrorStub = sinon.stub(console, "error");
          originalHistoryId = BackForward.historyId;
          originalHref = window.location.href;
          originalPagePath = BackForward.pagePath;
        });

        afterEach(() => {
          consoleErrorStub.restore();
          history.replaceState(null, "", originalHref);
          BackForward.historyId = originalHistoryId;
          BackForward.pagePath = originalPagePath;
        });

        const entryUrl = (path) => new URL(path, window.location.href).href;

        // The start of the document's page (see Hologram.#init), then a Back or Forward to the entry the
        // document was loaded for, which shows the rewritten address.
        const startAndReturn = async (documentEntry) => {
          BackForward.pagePath = documentEntry.pathname;
          BackForward.initHistoryId(documentEntry);

          handlePopstateEventStub.restore();
          Hologram.bootState = "rendered";
          history.replaceState(null, "", "/my-rewritten-path");
          globalThis.navigation.currentEntry = {key: "key-document-entry"};

          await Hologram.handlePopstateEvent({state: null});
        };

        const stubEntries = (entries) => {
          globalThis.navigation.entries = () => entries;
        };

        // The activation entry keeps the address the document was loaded under, and the shell ran
        // once the browser was on another entry. The entry is listed under the rewritten path,
        // which the return to it compares with.
        it("is read from the browser's list of entries when a script rewrote it and the browser left it before the shell ran", async () => {
          recordShell(
            {state: "history-current-entry"},
            {key: "key-other-entry", pathname: window.location.pathname},
          );

          stubNavigation({index: 0, key: "key-current-entry"});

          stubEntries([
            {key: "key-current-entry", url: window.location.href},
            {key: "key-document-entry", url: entryUrl("/my-rewritten-path")},
          ]);

          const documentEntry = BackForward.takeOverPopstates();

          assert.deepStrictEqual(documentEntry, {
            address: "/my-rewritten-path",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-rewritten-path",
            state: null,
          });

          await startAndReturn(documentEntry);

          assert.equal(history.state, BackForward.historyId);
          assert.equal(BackForward.untaggedEntries.size, 0);
        });

        // The shell's record holds the address from before the rewrite.
        it("is read from the browser's list of entries when a script rewrote it after the shell ran", async () => {
          recordShell({state: "history-current-entry"}, {state: null});
          stubNavigation({index: 0, key: "key-current-entry"});

          stubEntries([
            {key: "key-current-entry", url: window.location.href},
            {key: "key-document-entry", url: entryUrl("/my-rewritten-path")},
          ]);

          const documentEntry = BackForward.takeOverPopstates();

          assert.deepStrictEqual(documentEntry, {
            address: "/my-rewritten-path",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-rewritten-path",
            state: null,
          });

          await startAndReturn(documentEntry);

          assert.equal(history.state, BackForward.historyId);
          assert.equal(BackForward.untaggedEntries.size, 0);
        });

        it("is the shell's when the browser's list of entries doesn't hold the entry", () => {
          recordShell(
            {state: "history-current-entry"},
            {href: entryUrl("/my-shell-path"), pathname: "/my-shell-path"},
          );

          stubNavigation({index: 0, key: "key-current-entry"});
          stubEntries([{key: "key-current-entry", url: window.location.href}]);

          assert.equal(
            BackForward.takeOverPopstates().pathname,
            "/my-shell-path",
          );
        });

        it("is the one the document was loaded under when neither the browser's list of entries nor the shell's record holds the entry", () => {
          recordShell(
            {state: "history-current-entry"},
            {
              href: entryUrl("/my-shell-path"),
              key: "key-other-entry",
              pathname: "/my-shell-path",
            },
          );

          stubNavigation({index: 0, key: "key-current-entry"});
          stubEntries([{key: "key-current-entry", url: window.location.href}]);

          assert.equal(
            BackForward.takeOverPopstates().pathname,
            "/my-document-path",
          );
        });
      });

      // A popstate before the shell ran, or a push by a script.
      describe("move no popstate was recorded for", () => {
        beforeEach(() => {
          recordShell(null, {
            key: "key-current-entry",
            pathname: window.location.pathname,
          });
        });

        it("is a Back press when the entry is before the document's", () => {
          stubNavigation({index: 0, key: "key-current-entry"});

          assert.deepStrictEqual(BackForward.takeOverPopstates(), {
            address: "/my-document-path?a=1",
            hasLeftEntry: true,
            isMoveHandled: true,
            key: "key-document-entry",
            pathname: "/my-document-path",
            state: null,
          });

          sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
            isFoundByAddress: false,
            state: "history-current-entry",
          });
        });

        it("is a Back press in a reloaded document too", () => {
          stubLoad("reload");
          stubNavigation({index: 0, key: "key-current-entry"});

          BackForward.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        it("is a Forward press when the entry is after the document's and isn't the last", () => {
          stubNavigation({index: 2, key: "key-current-entry"}, 4);

          BackForward.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        it("is a Forward press to the last entry when its state is an id Hologram made", () => {
          history.replaceState("hologram-current-entry", null);
          stubNavigation({index: 2, key: "key-current-entry"});

          BackForward.takeOverPopstates();

          sinon.assert.calledOnce(handlePopstateEventStub);
        });

        // A push drops the entries after the one it is made from, so the pushed entry is the last.
        it("is a script's push to the last entry when its state isn't an id Hologram made", () => {
          stubNavigation({index: 2, key: "key-current-entry"});

          const documentEntry = BackForward.takeOverPopstates();

          assert.isTrue(documentEntry.hasLeftEntry);
          assert.isFalse(documentEntry.isMoveHandled);
          sinon.assert.notCalled(handlePopstateEventStub);
        });

        // No entries the earlier page pushed come with a document loaded by a navigation.
        it("isn't looked at in a document loaded by a navigation", () => {
          stubLoad("navigate");
          stubNavigation({index: 0, key: "key-current-entry"});

          BackForward.takeOverPopstates();

          sinon.assert.notCalled(handlePopstateEventStub);
        });
      });
    });

    // The same order goes by address, against the one the document was loaded from.
    describe("where the browser has no Navigation API", () => {
      let handlePopstateEventStub;

      beforeEach(() => {
        handlePopstateEventStub = sinon.stub(Hologram, "handlePopstateEvent");
      });

      it("takes the entry the browser is on when its address is the load's but for the fragment, and leaves a recorded popstate to the document's own entry", () => {
        recordShell(
          {state: "history-document-entry"},
          {href: `${window.location.href}#my-fragment`},
        );

        stubLoad("back_forward", `${window.location.href}#my-fragment`);

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: window.location.pathname,
          state: "history-current-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // Two visits of the same page, the second reloaded, and Back to the first before the start.
      it("takes the shell's record when the browser is on another entry with the load's address, and handles the recorded popstate", () => {
        recordShell(
          {state: "history-other-entry"},
          {href: window.location.href},
        );
        stubLoad("reload", window.location.href);
        history.replaceState("history-other-entry", null);

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: window.location.pathname,
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          href: window.location.href,
          key: null,
          state: "history-other-entry",
        });
      });

      it("takes the shell's record when its address is the load's, and handles the recorded popstate", () => {
        const recordedPopstate = {state: "history-current-entry"};
        recordShell(recordedPopstate);
        stubLoad("reload");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.calledOnceWithExactly(
          handlePopstateEventStub,
          recordedPopstate,
        );
      });

      it("returns no id when neither address is the load's", () => {
        recordShell(null, {
          href: window.location.href,
          pathname: window.location.pathname,
        });
        stubLoad("back_forward");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: true,
          isMoveHandled: true,
          key: null,
          pathname: "/my-document-path",
          state: null,
        });
      });

      // The address changed, which is all that is known of the move.
      it("handles a move no popstate was recorded for as a press found by address", () => {
        recordShell(null, {href: window.location.href});
        stubLoad("back_forward");

        BackForward.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });
      });

      // A change of address in a document loaded by a navigation is one a script made.
      it("takes the shell's record in a document loaded by a navigation", () => {
        recordShell(null);
        stubLoad("navigate");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      // The reload a document made for a press found by address comes with the entries the press
      // left, and a change of address since is one a script made.
      it("takes the shell's record in the reload a note was left for, and removes the note", () => {
        sessionStorage.setItem("hologram_reload_note", documentUrl());
        recordShell(null);
        stubLoad("reload");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });

      // A redirect can load the reload from another address than the one it was made for.
      it("takes the shell's record in a reload from another address than its note's", () => {
        sessionStorage.setItem(
          "hologram_reload_note",
          new URL("/my-other-path?a=1#my-fragment", window.location.href).href,
        );

        recordShell(null);
        stubLoad("reload");

        assert.deepStrictEqual(BackForward.takeOverPopstates(), {
          address: "/my-document-path?a=1",
          hasLeftEntry: false,
          isMoveHandled: false,
          key: null,
          pathname: "/my-document-path",
          state: "history-document-entry",
        });

        sinon.assert.notCalled(handlePopstateEventStub);
      });

      it("checks a reload whose note can't be read", () => {
        const getItemStub = sinon
          .stub(Object.getPrototypeOf(sessionStorage), "getItem")
          .throws(new DOMException("Access denied", "SecurityError"));

        recordShell(null);
        stubLoad("reload");

        try {
          BackForward.takeOverPopstates();
        } finally {
          getItemStub.restore();
        }

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });
      });

      it("checks a load by Back or Forward with a note, and removes the note", () => {
        sessionStorage.setItem("hologram_reload_note", documentUrl());
        recordShell(null);
        stubLoad("back_forward");

        BackForward.takeOverPopstates();

        sinon.assert.calledOnceWithExactly(handlePopstateEventStub, {
          isFoundByAddress: true,
          state: "history-current-entry",
        });

        assert.isNull(sessionStorage.getItem("hologram_reload_note"));
      });
    });
  });
});
