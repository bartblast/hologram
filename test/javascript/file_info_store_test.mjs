"use strict";

// Imported by path and installed by hand, for the reasons durability_test.mjs gives.
import fakeIndexedDB from "../../assets/node_modules/fake-indexeddb/build/esm/fakeIndexedDB.js";
import FDBDatabase from "../../assets/node_modules/fake-indexeddb/build/esm/FDBDatabase.js";
import FDBKeyRange from "../../assets/node_modules/fake-indexeddb/build/esm/FDBKeyRange.js";
import FDBObjectStore from "../../assets/node_modules/fake-indexeddb/build/esm/FDBObjectStore.js";
import forceCloseDatabase from "../../assets/node_modules/fake-indexeddb/build/esm/forceCloseDatabase.js";

import {assert, defineRuntimeGlobals, sinon} from "./support/helpers.mjs";

import FileInfoStore from "../../assets/js/file_info_store.mjs";

defineRuntimeGlobals();

describe("FileInfoStore", () => {
  const DATABASE_NAME = "hologram_file_info";

  const ENTRY_1 = {changedAt: 2, modifiedAt: 1};
  const ENTRY_2 = {changedAt: 4, modifiedAt: 3};

  let originalIndexedDB, originalKeyRange, rawConnections, store;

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

    rawConnections = [];
    store = await FileInfoStore.open();
  });

  // An open connection would block the delete, also after a failed test.
  afterEach(async () => {
    sinon.restore();

    await FileInfoStore.reset();
    rawConnections.forEach((db) => db.close());
    await deleteDatabase();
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
