"use strict";

import Deserializer from "./deserializer.mjs";
import Serializer from "./serializer.mjs";

// Stores the snapshots of pages and finds them again, by history entry and URL: in memory, in OPFS
// and in session storage. What a snapshot holds is up to the caller, apart from its URL and the list
// of scheduled actions its page waits for (see PendingActions).
export default class PageSnapshots {
  static #KEY_PREFIX = "hologram_page_snapshot_";

  // Numbers the snapshots saved, in the order they were made (see #write).
  static #saveCount = 0;

  // In-memory cache for page snapshots (fastest access)
  static #snapshots = new Map();

  // For each snapshot key whose copy in session storage a save on beforeunload of this document
  // wrote, that save's number (see #write). A copy an earlier document wrote has none.
  static #unloadSaves = new Map();

  // For each snapshot key whose snapshot is on its way to OPFS, the write in flight. The key's next
  // write waits for it (see #queueWrite).
  static #writes = new Map();

  // The snapshot saved for the given history entry under the given URL, or null when there is none.
  // An entry's id alone doesn't name its page: app code can push entries of its own with the id of
  // the page's. The URL stored in the snapshot is checked too, since the key holds only a hash of
  // it.
  static async get(historyId, url) {
    const pageSnapshot = await $.#read($.key(historyId, url));

    return pageSnapshot?.url === url ? pageSnapshot : null;
  }

  // The snapshots in memory that hold the given list of scheduled actions itself, not a copy of it.
  // There can be several, one for each URL the page was saved under.
  static holding(pendingActions) {
    return Array.from($.#snapshots.values()).filter(
      (pageSnapshot) => pageSnapshot?.pendingActions === pendingActions,
    );
  }

  // Made public to make tests easier
  //
  // What a snapshot is kept under, in memory and in storage. The URL goes in as a hash, since the
  // name of an OPFS file can't hold a slash and its length is limited.
  static key(historyId, url) {
    return `${$.#KEY_PREFIX}${historyId}_${$.#hash(url)}`;
  }

  // Moves the page snapshots in session storage to OPFS, one after the other. Session storage is
  // small and only hands a page over from one document to the next, and with a key per URL, every
  // URL an entry had when its document was left keeps a copy. Stops at the first write that fails,
  // which leaves the rest to the next document.
  //
  // A duplicated tab, or one a page opened, starts with a copy of the other tab's session storage,
  // and both tabs write to the same files. So a copy moved here can take the place of one the other
  // tab saved later.
  static async moveSessionCopies() {
    let snapshotKeys;

    // A browser that denies the page storage access throws on any use of session storage. There is
    // nothing to move then.
    try {
      snapshotKeys = Object.keys(sessionStorage).filter((key) =>
        key.startsWith($.#KEY_PREFIX),
      );
    } catch {
      return;
    }

    for (const snapshotKey of snapshotKeys) {
      const isDone = await $.#queueWrite(snapshotKey, () =>
        $.#moveSessionCopy(snapshotKey),
      );

      if (!isDone) {
        return;
      }
    }
  }

  // Saves the snapshot for the given history entry under the given URL. With forceSync it goes to
  // session storage alone, and is there before the first await: the browser doesn't wait for async
  // work when the page is closing.
  static async put(historyId, url, pageSnapshot, forceSync = false) {
    await $.#store($.key(historyId, url), pageSnapshot, forceSync);
  }

  // Stores a snapshot in memory again, under the key it has, after it changed there. With forceSync it
  // goes to session storage alone, as in put.
  static async putAgain(pageSnapshot, forceSync = false) {
    for (const [snapshotKey, heldSnapshot] of $.#snapshots) {
      if (heldSnapshot === pageSnapshot) {
        await $.#store(snapshotKey, pageSnapshot, forceSync);

        return;
      }
    }
  }

  // A 53-bit hash of the given string (cyrb53) in base 36.
  static #hash(string) {
    let h1 = 0xdeadbeef;
    let h2 = 0x41c6ce57;

    for (let i = 0; i < string.length; ++i) {
      const code = string.charCodeAt(i);
      h1 = Math.imul(h1 ^ code, 2654435761);
      h2 = Math.imul(h2 ^ code, 1597334677);
    }

    h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507);
    h1 ^= Math.imul(h2 ^ (h2 >>> 13), 3266489909);
    h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507);
    h2 ^= Math.imul(h1 ^ (h1 >>> 13), 3266489909);

    const hash = 4294967296 * (2097151 & h2) + (h1 >>> 0);

    return hash.toString(36);
  }

  // Moves the copy of a snapshot in session storage to OPFS, and answers whether the move can go on
  // to the next one. Never rejects, since the key's next write waits for it. The copy is read only
  // here, when the key's turn comes: a save that the turn waited for has removed an older copy.
  static async #moveSessionCopy(snapshotKey) {
    try {
      // A key with no URL hash was written before snapshots were kept by URL, and is looked up no
      // more. The history ids Hologram makes are UUIDs, which hold no underscore.
      if (!snapshotKey.slice($.#KEY_PREFIX.length).includes("_")) {
        sessionStorage.removeItem(snapshotKey);
        return true;
      }

      // An id from a state app code gave an entry can make a key that can't name a file, like one
      // with a slash. Only keys that surely can are moved, so that none stops the move of the others.
      if (!/^[\w-]{1,255}$/.test(snapshotKey)) {
        return true;
      }

      const serializedPageSnapshot = sessionStorage.getItem(snapshotKey);

      if (serializedPageSnapshot === null) {
        return true;
      }

      await $.#writeFile(snapshotKey, serializedPageSnapshot);

      // A copy this document wrote on beforeunload is left to the next document, since a save made
      // before it that waits behind this move would put its older state in the file. Another document
      // can have written a newer copy, while this one was in the back/forward cache.
      if (
        !$.#unloadSaves.has(snapshotKey) &&
        sessionStorage.getItem(snapshotKey) === serializedPageSnapshot
      ) {
        sessionStorage.removeItem(snapshotKey);
      }

      return true;
    } catch {
      // Nothing is lost, as the copy stays in session storage.
      return false;
    }
  }

  // One write to OPFS under a key at a time, in the order they were asked for. Saves under a key can
  // overlap, since the history id stays the same until the next page is shown, and two writes at
  // once can land in either order, so the earlier state could land last. The given function makes
  // the write, must not reject, and its answer is passed on.
  static async #queueWrite(snapshotKey, makeWrite) {
    const previousWrite = $.#writes.get(snapshotKey) ?? Promise.resolve();

    const write = previousWrite.then(makeWrite);

    $.#writes.set(snapshotKey, write);

    const result = await write;

    if ($.#writes.get(snapshotKey) === write) {
      $.#writes.delete(snapshotKey);
    }

    return result;
  }

  static async #read(snapshotKey) {
    // Try in-memory cache first (fastest) - returns deserialized object
    if ($.#snapshots.has(snapshotKey)) {
      return $.#snapshots.get(snapshotKey);
    }

    // Session storage second. A copy there is written on beforeunload, or when a write to OPFS
    // fails, both times with the page as it is then. A later save of the page that reaches OPFS
    // removes it, and so does the move the next document makes once it has mounted (see
    // moveSessionCopies). So the copy is never older than the one in OPFS, unless the
    // document died between a write to OPFS and the removal that follows it, or the tab started
    // with a copy of another's session storage. Until it is moved, an entry left through a
    // client-side navigation and later by a full page load has both, and the one in OPFS is the
    // older.
    let serializedSnapshot = null;

    // A browser that denies the page storage access throws on any use of session storage. The
    // copy in OPFS is then tried.
    try {
      serializedSnapshot = sessionStorage.getItem(snapshotKey);
    } catch (error) {
      console.error(
        "Failed to read page snapshot from session storage:",
        error,
      );
    }

    if (serializedSnapshot) {
      let deserializedSnapshot;

      // A stored snapshot that can't be read back counts as none, rather than Back failing for
      // good: the entry's page is then loaded afresh. The copy in OPFS is not tried, as it is the
      // older one.
      try {
        deserializedSnapshot = Deserializer.deserialize(serializedSnapshot);
      } catch (error) {
        console.error(
          "Failed to restore page snapshot from session storage:",
          error,
        );

        return null;
      }

      // Cache the deserialized snapshot in memory for faster subsequent access
      $.#snapshots.set(snapshotKey, deserializedSnapshot);

      return deserializedSnapshot;
    }

    // OPFS last. A copy there that can't be read back counts as none too.
    try {
      const root = await navigator.storage.getDirectory();
      const fileHandle = await root.getFileHandle(snapshotKey, {create: false});
      const file = await fileHandle.getFile();
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const serializedOpfsSnapshot = await file.text();

      const deserializedSnapshot = Deserializer.deserialize(
        serializedOpfsSnapshot,
      );

      // Cache the deserialized snapshot in memory for faster subsequent access
      $.#snapshots.set(snapshotKey, deserializedSnapshot);

      return deserializedSnapshot;
    } catch {
      return null;
    }
  }

  // Keeps the snapshot in memory under the given key and writes it to storage (see put).
  static async #store(snapshotKey, pageSnapshot, forceSync) {
    const saveNumber = ++$.#saveCount;

    // Always save deserialized object to in-memory cache first (fastest)
    $.#snapshots.set(snapshotKey, pageSnapshot);

    const serializedPageSnapshot = Serializer.serialize(pageSnapshot, "client");

    // For beforeunload: save synchronously to session storage only
    if (forceSync) {
      try {
        sessionStorage.setItem(snapshotKey, serializedPageSnapshot);
        $.#unloadSaves.set(snapshotKey, saveNumber);
      } catch (error) {
        console.error(
          "Failed to save page snapshot to session storage:",
          error,
        );
      }

      return;
    }

    await $.#queueWrite(snapshotKey, () =>
      $.#write(snapshotKey, serializedPageSnapshot, saveNumber),
    );
  }

  // Writes a snapshot to OPFS, with session storage as the fallback. Never rejects, since the
  // key's next write waits for it.
  static async #write(snapshotKey, serializedPageSnapshot, saveNumber) {
    // A save on beforeunload made after this one has put the newer copy in session storage, which
    // stays. The document can live on past beforeunload, when the unload is cancelled or the link
    // was a download, and this write then still finishes.
    const isSessionCopyNewer = () =>
      ($.#unloadSaves.get(snapshotKey) ?? 0) > saveNumber;

    try {
      await $.#writeFile(snapshotKey, serializedPageSnapshot);

      // Saved to OPFS, so an older copy in session storage goes
      if (!isSessionCopyNewer()) {
        sessionStorage.removeItem(snapshotKey);
        $.#unloadSaves.delete(snapshotKey);
      }
    } catch (opfsError) {
      console.error("Failed to save page snapshot to OPFS:", opfsError);

      if (isSessionCopyNewer()) {
        return;
      }

      // Fallback to session storage if OPFS fails
      try {
        sessionStorage.setItem(snapshotKey, serializedPageSnapshot);
        $.#unloadSaves.delete(snapshotKey);
      } catch (sessionStorageError) {
        console.error(
          "Failed to save page snapshot to session storage:",
          sessionStorageError,
        );
      }
    }
  }

  static async #writeFile(snapshotKey, serializedPageSnapshot) {
    const root = await navigator.storage.getDirectory();
    const fileHandle = await root.getFileHandle(snapshotKey, {create: true});
    const writable = await fileHandle.createWritable();
    await writable.write(serializedPageSnapshot);
    await writable.close();
  }
}

const $ = PageSnapshots;
