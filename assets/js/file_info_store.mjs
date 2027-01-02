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
// complete, and is rejected with the error of the transaction when that fails, also when it's because the
// browser closes the connection, like when the user clears the site's data. A call made after the connection
// was closed is rejected with an InvalidStateError, and then a new one can be opened.
//
// Safari keeps the transactions of a page that it keeps for the Back button, and the ones of other tabs wait
// for them until the user comes back. So when the page is put away, its transactions are aborted and its
// connection is closed. The calls that were running are rejected with an InvalidStateError too, as their
// entries are still there, and can be read or changed once the page is shown again.
//
// A browser can also suspend a page without putting it away, with its transactions, like Safari 26 does (see
// https://bugs.webkit.org/show_bug.cgi?id=315804). So a transaction on the entries that takes too long is
// aborted, and its call is rejected with a TimeoutError. The connection then counts as stuck, and isn't used
// until a transaction gets through again (see #waitUntilFree()).
export default class FileInfoStore {
  static #DATABASE_NAME = "hologram_file_info";
  static #ENTRIES = "entries";

  // The key in the object store below of how the device folds names (see #findFolding()).
  static #FOLDING = "folding";

  // The object store for what is known about the database as a whole.
  static #META = "meta";

  // How long the calls of open() wait for a connection, in milliseconds.
  static #OPEN_TIMEOUT = 5_000;

  // How long a transaction on the entries can take, in milliseconds. It usually takes less than one.
  static #TRANSACTION_TIMEOUT = 5_000;

  static #VERSION = 1;

  // The opening of the connection that this thread uses, or null when there's none (see #startOpening()).
  static #currentOpening = null;

  // The transactions of this thread that are running or wait for their turn, without the ones that #putAway()
  // or the time limit aborted.
  static #runningTransactions = new Set();

  // Resolves the promise below.
  static #show = () => {};

  // Resolves once the page is shown, which it is unless it was put away for the Back button.
  static #shown = Promise.resolve();

  // The window whose events are listened to.
  static #watchedWindow = null;

  #db;

  // What the device ignores in names, as options of FileLocks.foldName().
  #folding;

  #opening;

  static {
    // Already now, as the first call of open() can come when the page was just put away.
    FileInfoStore.#watchPage();
  }

  constructor(db, opening) {
    this.#db = db;
    this.#opening = opening;
  }

  // Gives the connection, which is opened on first use, or null when it can't be opened or how the device
  // folds names can't be found out. The next call tries again then.
  //
  // It also gives null when that takes too long, as the caller can hold locks that other tabs wait for. It can
  // wait without end behind a delete of the database, which waits for each tab that has it open, and a frozen
  // one doesn't let go. The opening still goes on. Until it's done the next calls get null at once, and after
  // that they get the connection.
  //
  // While the page is put away for the Back button, it waits until the page is shown again. While the
  // connection is stuck, it gives null at once.
  static async open() {
    $.#watchPage();
    $.#currentOpening ??= $.#startOpening();

    const opening = $.#currentOpening;
    const store = await opening.result;

    if (opening.isPutAway) {
      return $.open();
    }

    return opening.isStuck ? null : store;
  }

  // Drops the connection. For tests only.
  static async reset() {
    if ($.#currentOpening === null) {
      return;
    }

    // It comes after the calls that already wait for the connection, so they still make their requests, and
    // don't open a new one.
    await $.open();

    // Until each one is over, its time limit has a timer.
    await Promise.all(
      [...$.#runningTransactions].map(
        (transaction) =>
          new Promise((resolve) => {
            transaction.addEventListener("abort", resolve);
            transaction.addEventListener("complete", resolve);
          }),
      ),
    );

    const opening = $.#currentOpening;
    $.#currentOpening = null;
    opening?.db?.close();
  }

  static async #connect(opening) {
    // Reading the property can throw too, when the browser blocks storage.
    const request = globalThis.indexedDB.open($.#DATABASE_NAME, $.#VERSION);

    const db = await new Promise((resolve, reject) => {
      request.onerror = () => reject(request.error);
      request.onsuccess = () => resolve(request.result);

      request.onupgradeneeded = () => {
        // Already now, as the page can also be put away between the end of this transaction and the success.
        opening.db = request.result;
        $.#track(request.transaction);

        request.result.createObjectStore($.#ENTRIES);
        request.result.createObjectStore($.#META);

        // The page was put away while the request waited.
        if (opening.isPutAway) {
          request.transaction.abort();
        }
      };
    });

    opening.db = db;

    // The same, and nobody gets this connection any more.
    if (opening.isPutAway) {
      db.close();

      return null;
    }

    // The browser closed it, like when the user clears the site's data.
    db.onclose = () => $.#drop(opening);

    // Another tab deletes the database or needs a new version of it, and waits until this one lets go.
    db.onversionchange = () => {
      db.close();
      $.#drop(opening);
    };

    const store = new $(db, opening);

    try {
      await store.#loadFolding();
    } catch (error) {
      db.close();

      throw error;
    }

    return store;
  }

  // Makes open() give a new connection. One can be dropped more than once, and must not take a newer one with
  // it. The calls on the old one fail as on any closed connection, also when it was stuck.
  static #drop(opening) {
    opening.isStuck = false;

    if ($.#currentOpening === opening) {
      $.#currentOpening = null;
    }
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

  // Lets go of the database when the page is put away for the Back button. A page that is left for good takes
  // its transactions with it, and what they did can still be kept.
  static #putAway(event) {
    if (!event.persisted) {
      return;
    }

    // Nobody still needs an earlier promise, as the calls that wait for it start again below.
    $.#shown = new Promise((resolve) => {
      $.#show = resolve;
    });

    for (const transaction of $.#runningTransactions) {
      try {
        transaction.abort();
        $.#runningTransactions.delete(transaction);
      } catch {
        // It's already being committed, and nobody has to wait for it.
      }
    }

    const opening = $.#currentOpening;

    if (opening === null) {
      return;
    }

    $.#currentOpening = null;
    opening.isPutAway = true;
    opening.isStuck = false;
    opening.db?.close();

    // The calls that wait for the connection wait for the next one instead.
    opening.giveUp();
  }

  static #putAwayError() {
    return new DOMException("The page was put away", "InvalidStateError");
  }

  // Starts to open a connection, once the page is shown. Gives an object with what the opening has so far:
  //
  //   - db: the connection to the database, or null
  //   - giveUp: makes the calls of open() wait no longer
  //   - isPutAway: whether the page was put away, and with it the connection
  //   - isStuck: whether a transaction took too long, and none got through since
  //   - result: the promise that open() waits for, of the connection or null. It's never rejected
  static #startOpening() {
    const opening = {
      db: null,
      giveUp: null,
      isPutAway: false,
      isStuck: false,
      result: null,
    };

    const givenUp = new Promise((resolve) => {
      opening.giveUp = () => resolve(null);
    });

    const connect = async () => {
      await $.#shown;

      // It was put away again before this began.
      if (opening.isPutAway) {
        return null;
      }

      const timer = setTimeout(opening.giveUp, $.#OPEN_TIMEOUT);

      try {
        return await $.#connect(opening);
      } catch {
        $.#drop(opening);

        return null;
      } finally {
        clearTimeout(timer);

        // From now on the calls get the connection, also when the ones before gave up on it.
        opening.result = connected;
      }
    };

    const connected = connect();
    opening.result = Promise.race([connected, givenUp]);

    return opening;
  }

  // Keeps the transaction among the running ones until it's over.
  static #track(transaction) {
    $.#runningTransactions.add(transaction);

    for (const type of ["abort", "complete"]) {
      transaction.addEventListener(type, () =>
        $.#runningTransactions.delete(transaction),
      );
    }
  }

  static #timeoutError() {
    return new DOMException("The database is stuck", "TimeoutError");
  }

  // Marks the connection as stuck until a transaction on the entries gets through. That one has no time limit,
  // so it waits in the queue for as long as it takes, and only one is needed.
  static #waitUntilFree(opening) {
    if (opening.isStuck) {
      return;
    }

    opening.isStuck = true;

    const giveUp = () => {
      opening.db.close();
      $.#drop(opening);
    };

    try {
      // One that only reads could get through beside another one that reads and is stuck.
      const transaction = opening.db.transaction([$.#ENTRIES], "readwrite");
      $.#track(transaction);

      transaction.onabort = giveUp;

      transaction.oncomplete = () => {
        opening.isStuck = false;
      };

      transaction.objectStore($.#ENTRIES).get([]);
    } catch {
      // The connection was closed in the meantime.
      giveUp();
    }
  }

  // Listens for when the page is put away and shown again. The scripts of the tests can run without a window,
  // or put another one in place after this script was loaded. It can't use the short name of the class, which
  // isn't set yet when the class is made.
  static #watchPage() {
    const {window} = globalThis;

    if (!window || window === FileInfoStore.#watchedWindow) {
      return;
    }

    FileInfoStore.#watchedWindow = window;
    window.addEventListener("pagehide", (event) => $.#putAway(event));

    window.addEventListener("pageshow", () => $.#show());
  }

  // Deletes the entry and all the ones under it. Puts the given one in its place, if any, in the same
  // transaction.
  async clear(names, entry = null) {
    const key = this.#foldNames(names);

    await this.#transactEntries("readwrite", (entries) => {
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

    const request = await this.#transactEntries("readonly", (entries) =>
      entries.get(key),
    );

    return request.result ?? null;
  }

  // Puts what the function makes of the entry, or of null when there's none. Nothing is put when it gives
  // null. It's all in one transaction, so changes of one entry that run at the same time, in any tab, never
  // lose each other. The function can't be async, as the transaction would end while it's awaited.
  async update(names, change) {
    const key = this.#foldNames(names);

    await this.#transactEntries("readwrite", (entries) => {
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
  // once it's complete. The timeout is in milliseconds, or null for no limit.
  async #transact(storeName, mode, makeRequests, {timeout = null} = {}) {
    let transaction;

    try {
      transaction = this.#db.transaction([storeName], mode, {
        durability: "relaxed",
      });
    } catch (error) {
      // When the browser closes the connection, this fails already before the close event comes.
      $.#drop(this.#opening);

      throw error;
    }

    $.#track(transaction);

    const result = makeRequests(transaction.objectStore(storeName));

    let timer = null;

    const finished = new Promise((resolve, reject) => {
      // Not on the error event, which comes before the transaction has its error.
      // It has none when the page was put away. The calls are rejected only now and not already then, so no
      // operation goes on before FileLocks knows that the locks are lost.
      transaction.onabort = () =>
        reject(transaction.error ?? $.#putAwayError());

      transaction.oncomplete = resolve;

      if (timeout === null) {
        return;
      }

      const giveUp = () => {
        // It was aborted when the page was put away. Safari fires no abort event for one that still waited for
        // its turn then.
        if (!$.#runningTransactions.has(transaction)) {
          reject($.#putAwayError());

          return;
        }

        try {
          // Otherwise it could still change the entries later, when the locks of its call are gone.
          transaction.abort();
        } catch {
          // It's already being committed, so it isn't stuck.
          return;
        }

        $.#runningTransactions.delete(transaction);
        $.#waitUntilFree(this.#opening);

        // Not on the abort event, which Safari and Firefox fire only once the transaction gets its turn.
        reject($.#timeoutError());
      };

      // In two halves, as the time also passes while this page is suspended itself. Its timer can then come
      // before the events of a transaction that is done, which get the second half to come.
      timer = setTimeout(() => {
        timer = setTimeout(giveUp, timeout / 2);
      }, timeout / 2);
    });

    try {
      await finished;
    } finally {
      clearTimeout(timer);
    }

    return result;
  }

  // Makes the requests in a transaction on the entries, which can't take too long. The ones on the other object
  // store need no limit, as they're only made while the connection is opened, which has its own.
  async #transactEntries(mode, makeRequests) {
    if (this.#opening.isStuck) {
      throw $.#timeoutError();
    }

    return this.#transact($.#ENTRIES, mode, makeRequests, {
      timeout: $.#TRANSACTION_TIMEOUT,
    });
  }
}

const $ = FileInfoStore;
