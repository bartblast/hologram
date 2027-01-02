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
