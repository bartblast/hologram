"use strict";

import FileLocks from "./file_locks.mjs";

// What the browser's private file system (OPFS) can't keep about the client's files, like the times of a
// folder. It's in IndexedDB, in one database for all the tabs of the origin. That's the only copy: none of
// it is held in memory, so there's nothing to keep in sync between the tabs.
//
// Each file or folder can have an entry, a plain object whose fields can be missing:
//
//   - modifiedAt, changedAt: times in milliseconds since the epoch
//
// Its key is the list of names from the app's folder down, like ["dir", "a.txt"], and [] for that folder
// itself. Where the device takes two spellings of a name as one file, they have one key (see #foldNames()).
//
// The database can be missing or get lost alone, without the files, so whoever uses it must do without an
// entry.
//
// An instance is a connection to the database (see open()). Each of its functions starts its transaction in
// the call itself, before anything is awaited, so a call made while the locks of a path are held (see
// FileLocks.run()) comes before whatever the next holder does. The promise resolves once the transaction is
// complete. It's rejected with the error of the transaction, or with an InvalidStateError when the connection
// was closed meanwhile, and then a new one can be opened.
export default class FileInfoStore {
  static #DATABASE_NAME = "hologram_file_info";
  static #ENTRIES = "entries";

  // The key in the object store below of how the device folds names (see #findFolding()).
  static #FOLDING = "folding";

  // The object store for what is known about the database as a whole.
  static #META = "meta";

  static #VERSION = 1;

  // The promise of the connection that this thread uses, or null when there's none.
  static #opened = null;

  #db;

  // Makes open() give a new connection.
  #drop;

  // What the device ignores in names, as options of FileLocks.foldName().
  #folding;

  constructor(db, drop) {
    this.#db = db;
    this.#drop = drop;
  }

  // Gives the connection, which is opened on first use, or null when it can't be opened or how the device
  // folds names can't be found out. The next call tries again then.
  static open() {
    if ($.#opened === null) {
      // A connection can be dropped more than once, and must not take a newer one with it.
      const drop = () => {
        if ($.#opened === opened) {
          $.#opened = null;
        }
      };

      const opened = $.#connect(drop).catch(() => {
        drop();

        return null;
      });

      $.#opened = opened;
    }

    return $.#opened;
  }

  // Drops the connection. For tests only.
  static async reset() {
    const opened = $.#opened;
    $.#opened = null;

    const store = await opened;
    store?.#db.close();
  }

  static async #connect(drop) {
    // Reading the property can throw too, when the browser blocks storage.
    const request = globalThis.indexedDB.open($.#DATABASE_NAME, $.#VERSION);

    const db = await new Promise((resolve, reject) => {
      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);

      request.onupgradeneeded = () => {
        request.result.createObjectStore($.#ENTRIES);
        request.result.createObjectStore($.#META);
      };
    });

    // The browser closed it, like when the user clears the site's data.
    db.onclose = drop;

    // Another tab deletes the database or needs a new version of it, and waits until this one lets go.
    db.onversionchange = () => {
      db.close();
      drop();
    };

    const store = new $(db, drop);

    try {
      await store.#loadFolding();
    } catch (error) {
      db.close();

      throw error;
    }

    return store;
  }

  // Finds out what the device ignores in names: case, how a letter is composed, both or neither. That's up
  // to its file system, not to the browser alone, so it's tested with a folder in the root of OPFS, outside
  // the app's folder. The random suffix keeps the tests of two tabs apart.
  static async #findFolding() {
    const root = await navigator.storage.getDirectory();
    const suffix = crypto.randomUUID();
    const nameWith = (letter) => `hologram_${letter}_${suffix}`;

    const isThere = async (name) => {
      try {
        await root.getDirectoryHandle(name);

        return true;
      } catch (error) {
        if (error.name === "NotFoundError") {
          return false;
        }

        throw error;
      }
    };

    // The letter is "É", and each lookup differs from it in one way only.
    const name = nameWith("\u00C9");
    await root.getDirectoryHandle(name, {create: true});

    try {
      const folding = {
        foldCase: await isThere(nameWith("\u00E9")),
        foldComposition: await isThere(nameWith("E\u0301")),
      };

      // The user can clear the site's files meanwhile, and then the lookups tell nothing.
      if (!(await isThere(name))) {
        throw new Error("The folder of the test is gone");
      }

      return folding;
    } finally {
      // An empty folder that stays does no harm, while the answers are right.
      await root.removeEntry(name).catch(() => {});
    }
  }

  // Deletes the entry and all the ones under it. Puts the given one in its place, if any, in the same
  // transaction.
  async clear(names, entry = null) {
    const key = this.#foldNames(names);

    await this.#transact($.#ENTRIES, "readwrite", (entries) => {
      // A list comes after any text, so the range ends after all the names that can follow.
      entries.delete(globalThis.IDBKeyRange.bound(key, [...key, []]));

      if (entry !== null) {
        entries.put(entry, key);
      }
    });
  }

  // Gives the entry, or null when there's none.
  async get(names) {
    const key = this.#foldNames(names);

    const request = await this.#transact($.#ENTRIES, "readonly", (entries) =>
      entries.get(key),
    );

    return request.result ?? null;
  }

  // Puts what the function makes of the entry, or of null when there's none. Nothing is put when it gives
  // null. It's all in one transaction, so changes of one entry that run at the same time, in any tab, never
  // lose each other. The function can't be async, as the transaction would end while it's awaited.
  async update(names, change) {
    const key = this.#foldNames(names);

    await this.#transact($.#ENTRIES, "readwrite", (entries) => {
      const request = entries.get(key);

      request.onsuccess = () => {
        const entry = change(request.result ?? null);

        if (entry !== null) {
          entries.put(entry, key);
        }
      };
    });
  }

  // Gives the key of the names. Two names that the device keeps apart although they fold to one, like some
  // with "ß", share an entry, as only the device knows its own rules in full.
  #foldNames(names) {
    return names.map((name) => FileLocks.foldName(name, this.#folding));
  }

  // Keeps how names are folded, or takes what another tab kept first.
  async #keepFolding() {
    await this.#transact($.#META, "readwrite", (meta) => {
      const request = meta.get($.#FOLDING);

      request.onsuccess = () => {
        if (request.result === undefined) {
          meta.put(this.#folding, $.#FOLDING);
        } else {
          this.#folding = request.result;
        }
      };
    });
  }

  // Sets how names are folded, which is tested once per database. It throws when that can't be found out, as
  // a connection that folds in another way than the others would miss their entries, and they'd miss its own.
  async #loadFolding() {
    const request = await this.#transact($.#META, "readonly", (meta) =>
      meta.get($.#FOLDING),
    );

    if (request.result !== undefined) {
      this.#folding = request.result;

      return;
    }

    this.#folding = await $.#findFolding();

    try {
      await this.#keepFolding();
    } catch {
      // The answers are right all the same, and the next connection tests again.
    }
  }

  // Makes the requests in a transaction of their own on the object store, and gives their function's result
  // once it's complete.
  async #transact(storeName, mode, makeRequests) {
    let transaction;

    try {
      transaction = this.#db.transaction([storeName], mode, {
        durability: "relaxed",
      });
    } catch (error) {
      // When the browser closes the connection, this fails already before the close event comes.
      this.#drop();

      throw error;
    }

    const result = makeRequests(transaction.objectStore(storeName));

    await new Promise((resolve, reject) => {
      // Not on the error event, which comes before the transaction has its error.
      transaction.onabort = () => reject(transaction.error);
      transaction.oncomplete = resolve;
    });

    return result;
  }
}

const $ = FileInfoStore;
