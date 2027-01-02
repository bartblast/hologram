"use strict";

// What the browser's private file system (OPFS) can't keep about the client's files, like the times of a
// folder. It's in IndexedDB, in one database for all the tabs of the origin. That's the only copy: nothing
// is held in memory, so there's nothing to keep in sync between the tabs.
//
// Each file or folder can have an entry, a plain object whose fields can be missing:
//
//   - modifiedAt, changedAt: times in milliseconds since the epoch
//
// Its key is the list of names from the app's folder down, like ["dir", "a.txt"], and [] for that folder
// itself.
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

  // The object store for what is known about the database as a whole.
  static #META = "meta";

  static #VERSION = 1;

  // The promise of the connection that this thread uses, or null when there's none.
  static #opened = null;

  #db;

  // Makes open() give a new connection.
  #drop;

  constructor(db, drop) {
    this.#db = db;
    this.#drop = drop;
  }

  // Gives the connection, which is opened on first use, or null when it can't be opened. The next call tries
  // again then.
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

    return new $(db, drop);
  }

  // Deletes the entry and all the ones under it. Puts the given one in its place, if any, in the same
  // transaction.
  async clear(names, entry = null) {
    await this.#transact("readwrite", (entries) => {
      // A list comes after any text, so the range ends after all the names that can follow.
      entries.delete(globalThis.IDBKeyRange.bound(names, [...names, []]));

      if (entry !== null) {
        entries.put(entry, names);
      }
    });
  }

  // Gives the entry, or null when there's none.
  async get(names) {
    const request = await this.#transact("readonly", (entries) =>
      entries.get(names),
    );

    return request.result ?? null;
  }

  // Puts what the function makes of the entry, or of null when there's none. Nothing is put when it gives
  // null. It's all in one transaction, so changes of one entry that run at the same time, in any tab, never
  // lose each other. The function can't be async, as the transaction would end while it's awaited.
  async update(names, change) {
    await this.#transact("readwrite", (entries) => {
      const request = entries.get(names);

      request.onsuccess = () => {
        const entry = change(request.result ?? null);

        if (entry !== null) {
          entries.put(entry, names);
        }
      };
    });
  }

  // Makes the requests in a transaction of their own, and gives their function's result once it's complete.
  async #transact(mode, makeRequests) {
    let transaction;

    try {
      transaction = this.#db.transaction([$.#ENTRIES], mode, {
        durability: "relaxed",
      });
    } catch (error) {
      // When the browser closes the connection, this fails already before the close event comes.
      this.#drop();

      throw error;
    }

    const result = makeRequests(transaction.objectStore($.#ENTRIES));

    await new Promise((resolve, reject) => {
      // Not on the error event, which comes before the transaction has its error.
      transaction.onabort = () => reject(transaction.error);
      transaction.oncomplete = resolve;
    });

    return result;
  }
}

const $ = FileInfoStore;
