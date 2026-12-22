"use strict";

import Deserializer from "./deserializer.mjs";
import ERTS from "./erts.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import Serializer from "./serializer.mjs";

export default class EtsStorage {
  static #STORAGE_KEY = "hologram_ets";

  // Whether the stored ETS tables have been read. Tables saved before that would be the empty ones,
  // written over the stored ones.
  static isRestored = false;

  // Takes in the client ETS tables a document stored on leaving, when they were stored for the
  // identity this document was rendered for (see #adopt).
  static async restore() {
    await $.#read();

    $.isRestored = true;
  }

  // Stores the client ETS tables for the next document. They live for the whole document and can
  // hold what any identity it was in put in them, so they are stamped with the document's
  // identity only while its first period lasts (see IdentityTracker.tagFor).
  static async save() {
    const storageKey = $.#STORAGE_KEY;

    const serializedEts = Serializer.serialize(
      {
        identityTag: IdentityTracker.tagFor(IdentityTracker.documentPeriod),
        tables: ERTS.ets,
      },
      "client",
    );

    // Save to session storage first (guaranteed to complete synchronously)
    try {
      sessionStorage.setItem(storageKey, serializedEts);
    } catch (error) {
      console.error("Failed to save ETS to session storage:", error);
    }

    // Then try OPFS (async, may not complete before page unload on beforeunload)
    try {
      const root = await navigator.storage.getDirectory();
      const fileHandle = await root.getFileHandle(storageKey, {create: true});
      const writable = await fileHandle.createWritable();
      await writable.write(serializedEts);
      await writable.close();

      // Successfully saved to OPFS, clear session storage
      sessionStorage.removeItem(storageKey);
    } catch (opfsError) {
      console.error("Failed to save ETS to OPFS:", opfsError);
      // Session storage still has the data as fallback
    }
  }

  // Takes in the tables a document stored, when they were stored for the identity this document
  // was rendered for. Tables stored for another identity can hold another user's data, and ones
  // stored with no tag - before stored tables were tagged, or after the identity changed under
  // them - can hold anyone's: the tables are left as they are then, which at boot is empty.
  static #adopt(storedEts) {
    if (IdentityTracker.isCurrentTag(storedEts?.identityTag)) {
      ERTS.ets = storedEts.tables;
    }
  }

  static async #read() {
    const storageKey = $.#STORAGE_KEY;

    // Try OPFS first
    try {
      const root = await navigator.storage.getDirectory();
      const fileHandle = await root.getFileHandle(storageKey, {create: false});
      const file = await fileHandle.getFile();
      const serialized = await file.text();
      $.#adopt(Deserializer.deserialize(serialized));
      return;
    } catch {
      // Fall through to session storage
    }

    // Fallback to session storage if OPFS fails
    const serialized = sessionStorage.getItem(storageKey);

    if (serialized) {
      try {
        $.#adopt(Deserializer.deserialize(serialized));
      } catch (error) {
        console.error("Failed to restore ETS from session storage:", error);
        ERTS.ets = {}; // Reset to empty on deserialization failure
      }
    } else {
      // No stored state found, keep current (likely empty) state
    }
  }
}

const $ = EtsStorage;
