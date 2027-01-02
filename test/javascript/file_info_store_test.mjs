"use strict";

// Imported by path and installed by hand, for the reasons durability_test.mjs gives.
import fakeIndexedDB from "../../assets/node_modules/fake-indexeddb/build/esm/fakeIndexedDB.js";
import FDBDatabase from "../../assets/node_modules/fake-indexeddb/build/esm/FDBDatabase.js";
import FDBKeyRange from "../../assets/node_modules/fake-indexeddb/build/esm/FDBKeyRange.js";
import FDBObjectStore from "../../assets/node_modules/fake-indexeddb/build/esm/FDBObjectStore.js";
import forceCloseDatabase from "../../assets/node_modules/fake-indexeddb/build/esm/forceCloseDatabase.js";

import {
  assert,
  defineRuntimeGlobals,
  installOpfs,
  sinon,
} from "./support/helpers.mjs";

import FileInfoStore from "../../assets/js/file_info_store.mjs";

defineRuntimeGlobals();

describe("FileInfoStore", () => {
  const DATABASE_NAME = "hologram_file_info";

  const ENTRY_1 = {changedAt: 2, modifiedAt: 1};
  const ENTRY_2 = {changedAt: 4, modifiedAt: 3};

  let opfs,
    originalIndexedDB,
    originalKeyRange,
    originalLocks,
    originalStorage,
    rawConnections,
    store;

  const restoreNavigator = (name, original) =>
    original
      ? Object.defineProperty(navigator, name, original)
      : delete navigator[name];

  const restoreGlobal = (name, original) => {
    if (original) {
      Object.defineProperty(globalThis, name, original);
    } else {
      delete globalThis[name];
    }
  };

  const setGlobal = (name, descriptor) =>
    Object.defineProperty(globalThis, name, {
      configurable: true,
      ...descriptor,
    });

  // Gives the result of a request.
  const resultOf = (request) =>
    new Promise((resolve, reject) => {
      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);
    });

  const deleteDatabase = () =>
    resultOf(fakeIndexedDB.deleteDatabase(DATABASE_NAME));

  // Opens the database without the store, as another tab would.
  const openRaw = async (version) => {
    const db = await resultOf(fakeIndexedDB.open(DATABASE_NAME, version));
    rawConnections.push(db);

    return db;
  };

  // Gives all the entries, by their keys as JSON, without the store.
  const readAll = async () => {
    const db = await openRaw();
    const entries = db.transaction(["entries"]).objectStore("entries");

    const [keys, values] = await Promise.all([
      resultOf(entries.getAllKeys()),
      resultOf(entries.getAll()),
    ]);

    db.close();

    return Object.fromEntries(
      keys.map((key, index) => [JSON.stringify(key), values[index]]),
    );
  };

  // Puts an entry for each of the keys.
  const putAll = async (keys) => {
    for (const names of keys) {
      await store.update(names, () => ENTRY_1);
    }
  };

  const assertRejects = async (promise, name) => {
    const error = await promise.then(
      () => null,
      (reason) => reason,
    );

    assert.equal(error?.name, name);
  };

  // Makes each put fail as on a full disk: the transaction is aborted for it, and its requests get an
  // AbortError.
  const fillDisk = () => {
    const {put} = FDBObjectStore.prototype;

    sinon.stub(FDBObjectStore.prototype, "put").callsFake(function (...args) {
      const request = put.apply(this, args);
      this.transaction._abort("QuotaExceededError");

      return request;
    });
  };

  // Closes the store's connection as the browser would. Gives its close event as a promise, in an object, so
  // that awaiting this function doesn't wait for the event.
  const forceClose = async () => {
    const transaction = sinon.spy(FDBDatabase.prototype, "transaction");
    await store.get(["a"]);
    const [db] = transaction.thisValues;
    transaction.restore();

    const {promise, resolve} = Promise.withResolvers();
    db.addEventListener("close", resolve);

    // The event comes only after the transactions that are still running.
    store.get(["a"]).catch(() => {});
    forceCloseDatabase(db);

    return {closed: promise};
  };

  // Time for what runs in the stand-in for IndexedDB, which has no timers.
  const settle = async () => {
    for (let index = 0; index < 50; index++) {
      await new Promise((resolve) => setImmediate(resolve));
    }
  };

  // Tells later whether the promise is settled.
  const watch = (promise) => {
    const state = {isSettled: false};

    const finish = () => {
      state.isSettled = true;
    };

    promise.then(finish, finish);

    return state;
  };

  // As the browser does when the user leaves the page, by default when it keeps it for the Back button.
  const hidePage = ({persisted = true} = {}) =>
    window.dispatchEvent(
      Object.assign(new window.Event("pagehide"), {persisted}),
    );

  const showPage = () =>
    window.dispatchEvent(
      Object.assign(new window.Event("pageshow"), {persisted: true}),
    );

  const fakeTimeouts = () =>
    sinon.useFakeTimers({toFake: ["clearTimeout", "setTimeout"]});

  before(() => {
    originalIndexedDB = Object.getOwnPropertyDescriptor(
      globalThis,
      "indexedDB",
    );

    originalKeyRange = Object.getOwnPropertyDescriptor(
      globalThis,
      "IDBKeyRange",
    );
  });

  beforeEach(async () => {
    setGlobal("indexedDB", {value: fakeIndexedDB});
    setGlobal("IDBKeyRange", {value: FDBKeyRange});

    originalLocks = Object.getOwnPropertyDescriptor(navigator, "locks");
    originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");

    // The store tests with it how names are folded.
    opfs = installOpfs();

    rawConnections = [];
    store = await FileInfoStore.open();
  });

  // An open connection would block the delete, also after a failed test.
  afterEach(async () => {
    sinon.restore();
    showPage();

    await FileInfoStore.reset();
    rawConnections.forEach((db) => db.close());
    await deleteDatabase();

    restoreNavigator("locks", originalLocks);
    restoreNavigator("storage", originalStorage);
  });

  after(() => {
    restoreGlobal("indexedDB", originalIndexedDB);
    restoreGlobal("IDBKeyRange", originalKeyRange);
  });

  describe("clear()", () => {
    it("deletes the entry and all under it, and nothing else", async () => {
      await putAll([
        [],
        ["a"],
        ["a", ""],
        ["a", "b"],
        ["a", "b", "c"],
        ["a", "\uFFFF"],
        ["a", "\uFFFF", "\uFFFF"],
        ["a\u0000"],
        ["a "],
        ["a/b"],
        ["B", "a"],
        ["`", "\uFFFF"],
        ["b"],
      ]);

      await store.clear(["a"]);

      assert.sameMembers(Object.keys(await readAll()), [
        "[]",
        '["a\\u0000"]',
        '["a "]',
        '["a/b"]',
        '["B","a"]',
        '["`","\uFFFF"]',
        '["b"]',
      ]);
    });

    it("deletes the entries under one that isn't there", async () => {
      await putAll([["a", "b"], ["c"]]);

      await store.clear(["a"]);

      assert.deepStrictEqual(await readAll(), {'["c"]': ENTRY_1});
    });

    it("leaves the entries beside and above a nested one", async () => {
      await putAll([["a"], ["a", "b"], ["a", "b", "c"], ["a", "b2"]]);

      await store.clear(["a", "b"]);

      assert.deepStrictEqual(await readAll(), {
        '["a"]': ENTRY_1,
        '["a","b2"]': ENTRY_1,
      });
    });

    it("deletes all the entries for the app's folder", async () => {
      await putAll([[], ["a"], ["a", "b"], ["\uFFFF"]]);

      await store.clear([]);

      assert.deepStrictEqual(await readAll(), {});
    });

    it("puts the given entry in place of the deleted ones", async () => {
      await putAll([["a"], ["a", "b"], ["b"]]);

      await store.clear(["a"], ENTRY_2);

      assert.deepStrictEqual(await readAll(), {
        '["a"]': ENTRY_2,
        '["b"]': ENTRY_1,
      });
    });

    it("puts the given entry when there was none", async () => {
      await store.clear([], ENTRY_2);

      assert.deepStrictEqual(await readAll(), {"[]": ENTRY_2});
    });

    it("starts before another tab's change that is made after the call", async () => {
      await putAll([["a"]]);
      const db = await openRaw();

      const cleared = store.clear(["a"]);

      const put = resultOf(
        db
          .transaction(["entries"], "readwrite")
          .objectStore("entries")
          .put(ENTRY_2, ["a"]),
      );

      await Promise.all([cleared, put]);

      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_2});
    });

    it("deletes nothing when the disk is too full for the given entry", async () => {
      await putAll([["a"], ["a", "b"]]);
      fillDisk();

      await assertRejects(store.clear(["a"], ENTRY_2), "QuotaExceededError");

      assert.deepStrictEqual(await readAll(), {
        '["a"]': ENTRY_1,
        '["a","b"]': ENTRY_1,
      });
    });
  });

  describe("folding of names", () => {
    const UPPER = "\u00C9";
    const LOWER = "\u00E9";
    const UPPER_DECOMPOSED = "E\u0301";
    const LOWER_DECOMPOSED = "e\u0301";
    const SPELLINGS = [UPPER, LOWER, UPPER_DECOMPOSED, LOWER_DECOMPOSED];

    let getDirectory;

    // Puts another OPFS in place, and counts from then on how often its root is asked for.
    const install = (opts) => {
      opfs = installOpfs(opts);
      getDirectory = sinon.spy(navigator.storage, "getDirectory");
    };

    // Opens a new connection.
    const reopen = async () => {
      await FileInfoStore.reset();
      store = await FileInfoStore.open();
    };

    // Gives the answers that are kept in the database, without the store.
    const readKept = async () => {
      const db = await openRaw();

      const kept = await resultOf(
        db.transaction(["meta"]).objectStore("meta").get("folding"),
      );

      db.close();

      return kept;
    };

    // Gives the spellings that have the entry of the first one.
    const sameSpellings = async () => {
      await store.update(["dir", UPPER], () => ENTRY_1);
      const same = [];

      for (const name of SPELLINGS) {
        if ((await store.get(["dir", name])) !== null) {
          same.push(name);
        }
      }

      return same;
    };

    // The outer setup's connection has kept its answers.
    beforeEach(async () => {
      await FileInfoStore.reset();
      await deleteDatabase();
    });

    const mixes = [
      [
        "case and composition",
        {foldCase: true, foldComposition: true},
        SPELLINGS,
      ],
      ["case only", {foldCase: true, foldComposition: false}, [UPPER, LOWER]],
      [
        "composition only",
        {foldCase: false, foldComposition: true},
        [UPPER, UPPER_DECOMPOSED],
      ],
      ["neither", {foldCase: false, foldComposition: false}, [UPPER]],
    ];

    for (const [label, folding, same] of mixes) {
      it(`gives one entry to the spellings of one file, ${label}`, async () => {
        install(folding);
        await reopen();

        assert.deepStrictEqual(await sameSpellings(), same);
        assert.deepStrictEqual(await readKept(), folding);

        // The folder of the test is gone.
        assert.equal(opfs.files.size, 0);
      });
    }

    it("clears the entries in any spelling, and puts the given one", async () => {
      install({foldCase: true, foldComposition: true});
      await reopen();
      await putAll([[UPPER], [UPPER, "a"], ["b"]]);

      await store.clear([LOWER_DECOMPOSED], ENTRY_2);

      assert.deepStrictEqual(await store.get([UPPER]), ENTRY_2);
      assert.isNull(await store.get([UPPER, "a"]));
      assert.deepStrictEqual(await store.get(["B"]), ENTRY_1);
    });

    it("is tested once per database", async () => {
      install({foldCase: true, foldComposition: true});
      await reopen();
      await reopen();

      sinon.assert.calledOnce(getDirectory);
      assert.deepStrictEqual(await sameSpellings(), SPELLINGS);
    });

    it("is tested again after the database was deleted", async () => {
      install({foldCase: true, foldComposition: true});
      await reopen();
      await FileInfoStore.reset();
      await deleteDatabase();

      await reopen();

      sinon.assert.calledTwice(getDirectory);
      assert.deepStrictEqual(await sameSpellings(), SPELLINGS);
    });

    it("gives no connection and keeps no answer when the test fails", async () => {
      install({foldCase: true, foldComposition: true});
      getDirectory.restore();

      const failing = sinon
        .stub(navigator.storage, "getDirectory")
        .rejects(new DOMException("", "SecurityError"));

      const close = sinon.spy(FDBDatabase.prototype, "close");

      assert.isNull(await FileInfoStore.open());
      sinon.assert.calledOnce(close);
      assert.isUndefined(await readKept());

      // The next call tests again.
      failing.restore();
      store = await FileInfoStore.open();

      assert.deepStrictEqual(await sameSpellings(), SPELLINGS);
    });

    it("gives no connection without OPFS", async () => {
      delete navigator.storage;

      assert.isNull(await FileInfoStore.open());
    });

    it("deletes the folder of the test when a lookup fails", async () => {
      install({foldCase: true, foldComposition: true});
      const root = await navigator.storage.getDirectory();
      const {getDirectoryHandle} = root;

      sinon.stub(root, "getDirectoryHandle").callsFake((name, opts) => {
        if (opts?.create) {
          return getDirectoryHandle(name, opts);
        }

        throw new DOMException("", "UnknownError");
      });

      getDirectory.restore();
      sinon.stub(navigator.storage, "getDirectory").resolves(root);

      assert.isNull(await FileInfoStore.open());
      assert.isUndefined(await readKept());
      assert.equal(opfs.files.size, 0);
    });

    it("keeps the answers when the folder of the test can't be deleted", async () => {
      install({foldCase: true, foldComposition: true});
      const root = await navigator.storage.getDirectory();
      sinon.stub(root, "removeEntry").rejects(new DOMException("", "Error"));
      getDirectory.restore();
      sinon.stub(navigator.storage, "getDirectory").resolves(root);

      await reopen();

      assert.deepStrictEqual(await sameSpellings(), SPELLINGS);

      assert.deepStrictEqual(await readKept(), {
        foldCase: true,
        foldComposition: true,
      });
    });

    it("fails the test when its folder is gone before the lookups", async () => {
      install({foldCase: true, foldComposition: true});
      const root = await navigator.storage.getDirectory();
      const {getDirectoryHandle} = root;

      sinon.stub(root, "getDirectoryHandle").callsFake(async (name, opts) => {
        const handle = await getDirectoryHandle(name, opts);
        opfs.files.clear();

        return handle;
      });

      getDirectory.restore();
      sinon.stub(navigator.storage, "getDirectory").resolves(root);

      assert.isNull(await FileInfoStore.open());
      assert.isUndefined(await readKept());
    });

    it("uses another folder for each test", async () => {
      install();
      const root = await navigator.storage.getDirectory();
      const removeEntry = sinon.spy(root, "removeEntry");
      getDirectory.restore();
      sinon.stub(navigator.storage, "getDirectory").resolves(root);

      await reopen();
      await FileInfoStore.reset();
      await deleteDatabase();
      await reopen();

      sinon.assert.calledTwice(removeEntry);
      assert.notEqual(removeEntry.args[0][0], removeEntry.args[1][0]);
    });

    it("gives no connection when the kept answers can't be read", async () => {
      install({foldCase: true, foldComposition: true});
      await reopen();
      await putAll([[UPPER]]);
      await FileInfoStore.reset();

      const {get} = FDBObjectStore.prototype;

      const failing = sinon
        .stub(FDBObjectStore.prototype, "get")
        .callsFake(function (...args) {
          const request = get.apply(this, args);
          this.transaction._abort("UnknownError");

          return request;
        });

      const close = sinon.spy(FDBDatabase.prototype, "close");

      assert.isNull(await FileInfoStore.open());
      sinon.assert.calledOnce(close);

      // The next call tries again, and finds the entry by its folded key.
      failing.restore();
      store = await FileInfoStore.open();
      assert.deepStrictEqual(await store.get([LOWER]), ENTRY_1);
    });

    it("uses the answers when the disk is too full to keep them", async () => {
      install({foldCase: true, foldComposition: true});
      fillDisk();
      await reopen();
      sinon.restore();

      assert.isUndefined(await readKept());
      assert.deepStrictEqual(await sameSpellings(), SPELLINGS);
    });

    it("takes the answers that another tab kept first", async () => {
      install();
      const root = await navigator.storage.getDirectory();
      const {removeEntry} = root;
      const kept = {foldCase: true, foldComposition: true};

      // The last step of the test.
      sinon.stub(root, "removeEntry").callsFake(async (name) => {
        const db = await openRaw();

        await resultOf(
          db
            .transaction(["meta"], "readwrite")
            .objectStore("meta")
            .put(kept, "folding"),
        );

        return removeEntry(name);
      });

      getDirectory.restore();
      sinon.stub(navigator.storage, "getDirectory").resolves(root);

      await reopen();

      assert.deepStrictEqual(await sameSpellings(), SPELLINGS);
      assert.deepStrictEqual(await readKept(), kept);
    });
  });

  describe("get()", () => {
    it("gives the entry", async () => {
      await store.update(["a", "b"], () => ENTRY_1);
      await store.update(["a"], () => ENTRY_2);

      assert.deepStrictEqual(await store.get(["a", "b"]), ENTRY_1);
    });

    it("gives the entry of the app's folder", async () => {
      await store.update([], () => ENTRY_1);

      assert.deepStrictEqual(await store.get([]), ENTRY_1);
    });

    it("gives null when there's no entry", async () => {
      await putAll([["a"], ["a", "b", "c"]]);

      assert.isNull(await store.get(["a", "b"]));
    });

    it("starts before another tab's change that is made after the call", async () => {
      await putAll([["a"]]);
      const db = await openRaw();

      const got = store.get(["a"]);

      const put = resultOf(
        db
          .transaction(["entries"], "readwrite")
          .objectStore("entries")
          .put(ENTRY_2, ["a"]),
      );

      const [entry] = await Promise.all([got, put]);

      assert.deepStrictEqual(entry, ENTRY_1);
    });
  });

  describe("open()", () => {
    it("gives the same connection to all the calls", async () => {
      sinon.spy(fakeIndexedDB, "open");
      await FileInfoStore.reset();

      const [store_1, store_2] = await Promise.all([
        FileInfoStore.open(),
        FileInfoStore.open(),
      ]);

      assert.instanceOf(store_1, FileInfoStore);
      assert.strictEqual(store_2, store_1);
      assert.strictEqual(await FileInfoStore.open(), store_1);

      sinon.assert.calledOnceWithExactly(fakeIndexedDB.open, DATABASE_NAME, 1);
    });

    it("keeps the entries between connections", async () => {
      await putAll([["a"]]);
      await FileInfoStore.reset();

      const reopened = await FileInfoStore.open();

      assert.notStrictEqual(reopened, store);
      assert.deepStrictEqual(await reopened.get(["a"]), ENTRY_1);
    });

    it("gives null without IndexedDB", async () => {
      await FileInfoStore.reset();
      setGlobal("indexedDB", {value: undefined});

      assert.isNull(await FileInfoStore.open());
    });

    it("gives null when the browser blocks IndexedDB", async () => {
      await FileInfoStore.reset();

      setGlobal("indexedDB", {
        get: () => {
          throw new DOMException("", "SecurityError");
        },
      });

      assert.isNull(await FileInfoStore.open());
    });

    it("tries again after IndexedDB was missing", async () => {
      await FileInfoStore.reset();
      setGlobal("indexedDB", {value: undefined});
      await FileInfoStore.open();

      setGlobal("indexedDB", {value: fakeIndexedDB});

      assert.instanceOf(await FileInfoStore.open(), FileInfoStore);
    });

    it("tries again after the database couldn't be opened", async () => {
      await FileInfoStore.reset();
      await deleteDatabase();

      // A database of a newer version can't be opened.
      const db = await openRaw(2);
      assert.isNull(await FileInfoStore.open());

      db.close();
      await deleteDatabase();

      const reopened = await FileInfoStore.open();
      await reopened.update(["a"], () => ENTRY_1);

      assert.deepStrictEqual(await reopened.get(["a"]), ENTRY_1);
    });

    it("gives a new connection after the database was deleted", async () => {
      await putAll([["a"]]);

      // It would wait for the store's connection if that stayed open.
      await deleteDatabase();

      // Before any failed call, which would drop the old connection too.
      const reopened = await FileInfoStore.open();
      assert.notStrictEqual(reopened, store);

      await assertRejects(store.get(["a"]), "InvalidStateError");
      await assertRejects(store.clear(["a"]), "InvalidStateError");

      await assertRejects(
        store.update(["a"], () => ENTRY_1),
        "InvalidStateError",
      );

      assert.isNull(await reopened.get(["a"]));

      await reopened.update(["a"], () => ENTRY_2);
      assert.deepStrictEqual(await reopened.get(["a"]), ENTRY_2);
    });

    it("gives a new connection after the browser closed the old one", async () => {
      await putAll([["a"]]);

      const {closed} = await forceClose();
      await closed;

      // Before any failed call, which would drop the old connection too.
      const reopened = await FileInfoStore.open();
      assert.notStrictEqual(reopened, store);

      await assertRejects(store.get(["a"]), "InvalidStateError");
      assert.deepStrictEqual(await reopened.get(["a"]), ENTRY_1);
    });

    it("gives a new connection while the browser is still closing the old one", async () => {
      await putAll([["a"]]);

      let isClosed = false;
      const {closed} = await forceClose();

      closed.then(() => {
        isClosed = true;
      });

      await assertRejects(store.get(["a"]), "InvalidStateError");
      const reopening = FileInfoStore.open();
      assert.isFalse(isClosed);

      const reopened = await reopening;
      assert.notStrictEqual(reopened, store);
      assert.deepStrictEqual(await reopened.get(["a"]), ENTRY_1);

      // The event of the old connection leaves the new one alone.
      await closed;
      assert.strictEqual(await FileInfoStore.open(), reopened);
    });
  });

  describe("open() behind a delete of the database that another tab holds up", () => {
    let clock, deleting, holder;

    beforeEach(async () => {
      await putAll([["a"]]);
      await FileInfoStore.reset();

      // It doesn't let go when the database is deleted, like a frozen tab.
      holder = await openRaw();
      deleting = deleteDatabase();

      clock = fakeTimeouts();
      sinon.spy(fakeIndexedDB, "open");
    });

    it("gives null after five seconds, and then at once", async () => {
      const opened = FileInfoStore.open();
      const state = watch(opened);

      await settle();
      clock.tick(4_999);
      await settle();
      assert.isFalse(state.isSettled);

      clock.tick(1);
      assert.isNull(await opened);

      assert.isNull(await FileInfoStore.open());
      sinon.assert.calledOnce(fakeIndexedDB.open);
    });

    it("gives the connection that comes later", async () => {
      const opened = FileInfoStore.open();
      await settle();
      clock.tick(5_000);
      await opened;

      holder.close();
      await deleting;
      await settle();

      const late = await FileInfoStore.open();
      assert.instanceOf(late, FileInfoStore);
      assert.strictEqual(await FileInfoStore.open(), late);
      sinon.assert.calledOnce(fakeIndexedDB.open);

      await late.update(["a"], () => ENTRY_2);
      assert.deepStrictEqual(await late.get(["a"]), ENTRY_2);
    });

    it("tries again when the opening fails later", async () => {
      const opened = FileInfoStore.open();
      await settle();
      clock.tick(5_000);
      await opened;

      const failing = sinon
        .stub(navigator.storage, "getDirectory")
        .rejects(new DOMException("", "SecurityError"));

      holder.close();
      await deleting;
      await settle();
      failing.restore();

      assert.instanceOf(await FileInfoStore.open(), FileInfoStore);
      sinon.assert.calledTwice(fakeIndexedDB.open);
    });

    it("gives the connection when it comes in time", async () => {
      const opened = FileInfoStore.open();
      await settle();
      clock.tick(4_999);

      holder.close();
      await deleting;

      assert.instanceOf(await opened, FileInfoStore);
      assert.equal(clock.countTimers(), 0);
    });
  });

  describe("a page that is put away for the Back button", () => {
    // Makes a call of the store whose transaction starts and then never goes on, as in a page that the browser
    // suspends. Gives the promise of the call in an object, and its transaction.
    const startStuck = async (call) => {
      const spy = sinon.spy(FDBDatabase.prototype, "transaction");
      const result = call();
      const [transaction] = spy.returnValues;
      spy.restore();

      transaction._start = () => {
        transaction._started = true;
      };

      await settle();

      return {result, transaction};
    };

    const putFromAnotherTab = async () => {
      const db = await openRaw();

      return resultOf(
        db
          .transaction(["entries"], "readwrite")
          .objectStore("entries")
          .put(ENTRY_2, ["a"]),
      );
    };

    for (const [label, call] of [
      ["get()", () => store.get(["a"])],
      ["clear()", () => store.clear(["a"])],
      ["update()", () => store.update(["a"], () => ENTRY_1)],
    ]) {
      it(`${label} is rejected, and doesn't hold up another tab`, async () => {
        const {result} = await startStuck(call);
        const state = watch(result);

        const put = putFromAnotherTab();
        const putState = watch(put);
        await settle();
        assert.isFalse(putState.isSettled);

        hidePage();

        // Only the event of the transaction rejects it, after all the listeners of pagehide.
        for (let index = 0; index < 20; index++) {
          await Promise.resolve();
        }

        assert.isFalse(state.isSettled);

        await assertRejects(result, "InvalidStateError");
        await put;
        assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_2});
      });
    }

    it("leaves a transaction alone that is being committed", async () => {
      const spy = sinon.spy(FDBDatabase.prototype, "transaction");
      const updated = store.update(["a"], () => ENTRY_1);
      const [transaction] = spy.returnValues;
      spy.restore();

      const abort = sinon
        .stub(transaction, "abort")
        .throws(new DOMException("", "InvalidStateError"));

      hidePage();
      await updated;

      sinon.assert.calledOnce(abort);
      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_1});
    });

    it("lets another tab delete the database", async () => {
      hidePage();

      // The connection would close for the delete too.
      const close = sinon.spy(FDBDatabase.prototype, "close");
      await deleteDatabase();

      sinon.assert.notCalled(close);
    });

    it("opens the next connection once it's shown again", async () => {
      await putAll([["a"]]);
      hidePage();
      sinon.spy(fakeIndexedDB, "open");

      const opened = FileInfoStore.open();
      const state = watch(opened);

      // A second event without a pageshow in between.
      hidePage();
      await settle();

      assert.isFalse(state.isSettled);
      sinon.assert.notCalled(fakeIndexedDB.open);

      await assertRejects(store.get(["a"]), "InvalidStateError");

      showPage();
      const reopened = await opened;

      assert.notStrictEqual(reopened, store);
      assert.deepStrictEqual(await reopened.get(["a"]), ENTRY_1);
      assert.strictEqual(await FileInfoStore.open(), reopened);
      sinon.assert.calledOnce(fakeIndexedDB.open);
    });

    it("opens the first connection only once it's shown again", async () => {
      // A copy of the script that hasn't opened one yet.
      const {default: OtherStore} =
        await import("../../assets/js/file_info_store.mjs?unopened");

      hidePage();
      const opened = OtherStore.open();
      const state = watch(opened);
      await settle();
      assert.isFalse(state.isSettled);

      showPage();
      assert.instanceOf(await opened, OtherStore);
      await OtherStore.reset();
    });

    it("counts the five seconds from when it's shown again", async () => {
      await FileInfoStore.reset();
      const holder = await openRaw();
      const deleting = deleteDatabase();
      const clock = fakeTimeouts();

      const opened = FileInfoStore.open();
      const state = watch(opened);
      await settle();
      clock.tick(4_000);

      hidePage();
      clock.tick(60_000);
      await settle();
      assert.isFalse(state.isSettled);

      showPage();
      await settle();
      clock.tick(4_999);
      await settle();
      assert.isFalse(state.isSettled);

      clock.tick(1);
      assert.isNull(await opened);

      holder.close();
      await deleting;
      await settle();
      assert.instanceOf(await FileInfoStore.open(), FileInfoStore);
    });

    it("opens a new connection when it was put away at any point of the opening", async () => {
      // More than the opening of a new database takes, which the last round makes sure of.
      const ROUND_COUNT = 40;
      let isOpened = false;

      for (let count = 0; count < ROUND_COUNT; count++) {
        await FileInfoStore.reset();
        await deleteDatabase();

        const completed = [];
        const {_createTransaction} = FDBDatabase.prototype;

        const stub = sinon
          .stub(FDBDatabase.prototype, "_createTransaction")
          .callsFake(function (...args) {
            const transaction = _createTransaction.apply(this, args);

            transaction.addEventListener("complete", () =>
              completed.push(transaction),
            );

            return transaction;
          });

        const opened = FileInfoStore.open();
        const state = watch(opened);

        for (let index = 0; index < count; index++) {
          await new Promise((resolve) => setImmediate(resolve));
        }

        isOpened = state.isSettled;
        hidePage();
        completed.length = 0;
        await settle();

        // A suspended page would hold up other tabs with a transaction that isn't aborted, which goes on here.
        assert.isEmpty(completed, `put away after ${count} tasks`);

        showPage();
        stub.restore();

        store = isOpened ? await FileInfoStore.open() : await opened;
        await store.update(["a"], () => ENTRY_1);
        assert.deepStrictEqual(await store.get(["a"]), ENTRY_1);
      }

      assert.isTrue(isOpened);
    });

    it("closes a connection that comes after it was put away", async () => {
      await FileInfoStore.reset();
      const close = sinon.spy(FDBDatabase.prototype, "close");
      const transaction = sinon.spy(FDBDatabase.prototype, "transaction");

      const opened = FileInfoStore.open();
      await Promise.resolve();
      hidePage();
      await settle();

      sinon.assert.calledOnce(close);
      sinon.assert.notCalled(transaction);

      showPage();
      assert.instanceOf(await opened, FileInfoStore);
    });

    it("closes the connection of a new database before it's given", async () => {
      await FileInfoStore.reset();
      await deleteDatabase();

      const {_createTransaction} = FDBDatabase.prototype;
      const close = sinon.spy(FDBDatabase.prototype, "close");
      let closeCount = null;

      sinon
        .stub(FDBDatabase.prototype, "_createTransaction")
        .callsFake(function (...args) {
          const transaction = _createTransaction.apply(this, args);

          transaction.addEventListener("complete", () => {
            if (closeCount === null) {
              hidePage();
              closeCount = close.callCount;
            }
          });

          return transaction;
        });

      const opened = FileInfoStore.open();
      await settle();
      assert.equal(closeCount, 1);

      showPage();
      assert.instanceOf(await opened, FileInfoStore);
    });

    it("changes nothing when the page is left for good", async () => {
      const updated = store.update(["a"], () => ENTRY_1);

      hidePage({persisted: false});
      await updated;

      assert.strictEqual(await FileInfoStore.open(), store);
      assert.deepStrictEqual(await store.get(["a"]), ENTRY_1);
    });

    it("isn't needed without a window", async () => {
      await FileInfoStore.reset();
      const original = Object.getOwnPropertyDescriptor(globalThis, "window");
      setGlobal("window", {value: undefined, writable: true});

      try {
        assert.instanceOf(await FileInfoStore.open(), FileInfoStore);
      } finally {
        restoreGlobal("window", original);
      }
    });
  });

  describe("a transaction behind one of another tab that the browser suspended", () => {
    let clock, release, transactions;

    // Starts a transaction on the entries in another tab that goes on only once it's released.
    const suspendAnotherTab = async (mode = "readwrite") => {
      const db = await openRaw();
      const transaction = db.transaction(["entries"], mode);
      const start = transaction._start;

      transaction._start = () => {
        transaction._started = true;
      };

      await settle();

      release = async () => {
        start.call(transaction);
        await settle();
      };
    };

    // As in Safari, which fires no abort event for a transaction that waits for its turn.
    const dropEvents = (transaction) =>
      sinon.stub(transaction, "dispatchEvent");

    // Lets a call run into the time limit.
    const getStuck = async () => {
      const result = store.get(["a"]);
      clock.tick(5_000);
      await assertRejects(result, "TimeoutError");
    };

    beforeEach(async () => {
      await putAll([["a"]]);
      await suspendAnotherTab();

      clock = fakeTimeouts();
      transactions = sinon.spy(FDBDatabase.prototype, "transaction");
    });

    // The connections can't be closed for the delete of the database before it's done.
    afterEach(() => release());

    for (const [label, call] of [
      ["get()", () => store.get(["a"])],
      ["clear()", () => store.clear(["a"])],
      ["update()", () => store.update(["a"], () => ENTRY_2)],
    ]) {
      it(`${label} is rejected after five seconds, and changes nothing later`, async () => {
        const result = call();
        const state = watch(result);

        await settle();
        clock.tick(4_999);
        await settle();
        assert.isFalse(state.isSettled);

        clock.tick(1);
        await assertRejects(result, "TimeoutError");

        await release();
        assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_1});
      });
    }

    it("is rejected when the browser fires no abort event", async () => {
      const result = store.get(["a"]);
      dropEvents(transactions.firstCall.returnValue);

      clock.tick(5_000);
      await assertRejects(result, "TimeoutError");
    });

    it("makes the next calls fail at once", async () => {
      await getStuck();
      transactions.resetHistory();

      assert.isNull(await FileInfoStore.open());
      await assertRejects(store.get(["a"]), "TimeoutError");
      await assertRejects(store.clear(["a"]), "TimeoutError");
      await assertRejects(
        store.update(["a"], () => ENTRY_2),
        "TimeoutError",
      );

      sinon.assert.notCalled(transactions);
      assert.equal(clock.countTimers(), 0);
    });

    it("gives the same connection again once one gets through", async () => {
      await getStuck();
      await release();

      assert.strictEqual(await FileInfoStore.open(), store);
      await store.update(["a"], () => ENTRY_2);
      assert.deepStrictEqual(await store.get(["a"]), ENTRY_2);
    });

    it("waits for its turn only once when several calls take too long", async () => {
      const results = [store.clear(["a"]), store.get(["a"])];
      clock.tick(5_000);

      for (const result of results) {
        await assertRejects(result, "TimeoutError");
      }

      sinon.assert.calledThrice(transactions);
    });

    it("stays stuck while another tab is suspended in one that reads", async () => {
      await release();
      await suspendAnotherTab("readonly");

      const cleared = store.clear(["a"]);
      clock.tick(5_000);
      await assertRejects(cleared, "TimeoutError");
      await settle();

      assert.isNull(await FileInfoStore.open());
    });

    it("gives a new connection when the one that waits for its turn fails", async () => {
      await getStuck();
      transactions.lastCall.returnValue._abort("UnknownError");
      await settle();

      const reopened = await FileInfoStore.open();
      assert.instanceOf(reopened, FileInfoStore);
      assert.notStrictEqual(reopened, store);
      await assertRejects(store.get(["a"]), "InvalidStateError");
    });

    it("gives a new connection when the stuck one was closed", async () => {
      await getStuck();
      transactions.firstCall.thisValue.onversionchange();

      await assertRejects(store.get(["a"]), "InvalidStateError");

      const reopened = await FileInfoStore.open();
      assert.instanceOf(reopened, FileInfoStore);
      assert.notStrictEqual(reopened, store);
    });

    it("gives a new connection when it was closed before the time limit", async () => {
      const result = store.get(["a"]);
      dropEvents(transactions.firstCall.returnValue);
      transactions.firstCall.thisValue.onversionchange();

      clock.tick(5_000);
      await assertRejects(result, "TimeoutError");

      await assertRejects(store.get(["a"]), "InvalidStateError");
      assert.instanceOf(await FileInfoStore.open(), FileInfoStore);
    });

    it("gives a new connection when the page was put away meanwhile", async () => {
      await getStuck();
      const waiting = transactions.lastCall.returnValue;
      const abort = sinon.spy(waiting, "abort");
      dropEvents(waiting);

      hidePage();
      sinon.assert.calledOnce(abort);
      showPage();

      const reopened = await FileInfoStore.open();
      assert.instanceOf(reopened, FileInfoStore);
      assert.notStrictEqual(reopened, store);
      await assertRejects(store.get(["a"]), "InvalidStateError");
    });

    for (const [label, closeBefore] of [
      ["", () => {}],
      [
        ", also when its connection was closed before",
        () => transactions.firstCall.thisValue.onversionchange(),
      ],
    ]) {
      it(`is rejected as closed when the page was put away and no abort event came${label}`, async () => {
        const result = store.get(["a"]);
        dropEvents(transactions.firstCall.returnValue);

        closeBefore();
        hidePage();
        showPage();
        clock.tick(5_000);

        await assertRejects(result, "InvalidStateError");
        assert.instanceOf(await FileInfoStore.open(), FileInfoStore);
      });
    }

    it("isn't given up when this page was suspended itself", async () => {
      await release();

      const updated = store.update(["a"], () => ENTRY_2);

      // The timer comes before the events of the transaction.
      clock.jump(60_000);
      await updated;

      assert.strictEqual(await FileInfoStore.open(), store);
      assert.deepStrictEqual(await store.get(["a"]), ENTRY_2);
    });

    it("isn't given up while it's being committed", async () => {
      await release();

      const updated = store.update(["a"], () => ENTRY_2);

      sinon
        .stub(transactions.lastCall.returnValue, "abort")
        .throws(new DOMException("", "InvalidStateError"));

      clock.tick(5_000);
      await updated;

      assert.strictEqual(await FileInfoStore.open(), store);
      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_2});
    });

    it("leaves no timer when it ends in time", async () => {
      await release();
      await store.get(["a"]);

      assert.equal(clock.countTimers(), 0);
    });
  });

  describe("update()", () => {
    it("puts what the function makes of the entry", async () => {
      await putAll([["a"], ["a", "b"]]);

      await store.update(["a"], (entry) => ({...entry, changedAt: 9}));

      assert.deepStrictEqual(await readAll(), {
        '["a"]': {changedAt: 9, modifiedAt: 1},
        '["a","b"]': ENTRY_1,
      });
    });

    it("calls the function with null when there's no entry", async () => {
      const change = sinon.stub().returns(ENTRY_1);

      await store.update(["a"], change);

      sinon.assert.calledOnceWithExactly(change, null);
      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_1});
    });

    it("puts nothing when the function gives null", async () => {
      await putAll([["a"]]);

      await store.update(["a"], () => null);
      await store.update(["b"], () => null);

      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_1});
    });

    it("keeps both of two changes that are made at once", async () => {
      await Promise.all([
        store.update(["a"], (entry) => ({...entry, modifiedAt: 1})),
        store.update(["a"], (entry) => ({...entry, changedAt: 2})),
      ]);

      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_1});
    });

    it("starts before another tab's change that is made after the call", async () => {
      const db = await openRaw();

      const updated = store.update(["a"], () => ENTRY_1);

      const put = resultOf(
        db
          .transaction(["entries"], "readwrite")
          .objectStore("entries")
          .put(ENTRY_2, ["a"]),
      );

      await Promise.all([updated, put]);

      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_2});
    });

    it("keeps the entry as it was when the disk is full", async () => {
      await putAll([["a"]]);
      fillDisk();

      await assertRejects(
        store.update(["a"], () => ENTRY_2),
        "QuotaExceededError",
      );

      assert.deepStrictEqual(await readAll(), {'["a"]': ENTRY_1});
    });
  });
});
