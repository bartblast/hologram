"use strict";

// Names this browser's replica to the server on a full page load, which can carry nothing but
// cookies. The page then says up to which of the replica's batches its rows include, so that a
// counter move still queued isn't counted again over them (see Batches.landIncluded).
//
// Holds the replica's id alone, never its token. Where cookies are blocked, setting one does nothing.
export default class ReplicaCookie {
  // The queue outlives the browser being closed, so the cookie has to as well. 400 days is the most
  // Chrome allows, and Safari keeps a cookie set by a script for 7 days at most.
  static MAX_AGE_SECONDS = 34_560_000;

  static NAME = "hologram_replica";

  static clear() {
    ReplicaCookie.#write("", 0);
  }

  static set(replicaId) {
    ReplicaCookie.#write(replicaId, ReplicaCookie.MAX_AGE_SECONDS);
  }

  static #write(value, maxAge) {
    const secure = window.location.protocol === "https:" ? "; Secure" : "";

    document.cookie = `${ReplicaCookie.NAME}=${value}; Path=/; SameSite=Lax; Max-Age=${maxAge}${secure}`;
  }
}
