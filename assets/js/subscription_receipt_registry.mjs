"use strict";

import Type from "./type.mjs";

export default class SubscriptionReceiptRegistry {
  // Keyed by the encoded form of {channel, cid} (via Type.encodeMapKey).
  // Each value is the original Hologram-typed tuple
  // Type.tuple([channel, cid, token]) from the wire - kept as-is so the
  // handshake POST can ship values straight back without conversion.
  static entries = new Map();

  // The copies of `entries` that page requests still on their way claimed (see `claim/0`).
  static claims = new Set();

  // The keys each claim held when it was taken, which the page request's adds and drops were worked
  // out from (see `mergeReply/2`).
  static #claimedKeys = new WeakMap();

  // A copy of the entries, which a page request claims and the page's mount starts the registry
  // from (see Hologram.#mountPage). Kept in `claims` until the next mount, or until the request
  // brings no page, so that what the live connection sends meanwhile goes into it too (see
  // `mergeStreamed/2` and `refreshStreamed/1`).
  static claim() {
    const claim = new Map($.entries);
    $.claims.add(claim);
    $.#claimedKeys.set(claim, new Set(claim.keys()));

    return claim;
  }

  // Whether the registry holds a receipt for the given Hologram-typed channel and cid.
  static has(channel, cid) {
    return $.entries.has(Type.encodeMapKey(Type.tuple([channel, cid])));
  }

  // Removes the dropped {channel, cid} keys (idempotent if absent), then adds
  // the new {channel, cid, token} entries (overwriting any existing entry for
  // the same key). Entries not mentioned in either list are left in place.
  // Both args are Hologram-typed lists of tuples - adds carries
  // {channel, cid, token} triples; drops carries {channel, cid} pairs.
  static merge(adds, drops) {
    $.#mergeInto($.entries, adds, drops);
  }

  // Merges a command's reply into the entries, and its drops into every claim. The server revoked
  // a dropped receipt's token for the whole tab, so no page on its way may be mounted with it. Drops
  // the server refused, because the tab's page moved on, revoked nothing and stay out of the claims:
  // the page on its way may hold the subscription on the server. An
  // add goes into a claim only for a key the claim held when it was taken: the page's answer adds
  // no receipt for such a key, unless its run changed the user, counting on the claim to hold a
  // valid one. Other adds were made for the page that sent the command, and stay out.
  static mergeReply(adds, drops, dropsRefused = false) {
    $.merge(adds, drops);

    const claimDrops = dropsRefused ? Type.list() : drops;

    for (const claim of $.claims) {
      const claimedKeys = $.#claimedKeys.get(claim);

      const claimedAdds = Type.listToArray(adds).filter((triple) => {
        const [channel, cid] = Type.tupleToArray(triple);
        return claimedKeys.has(Type.encodeMapKey(Type.tuple([channel, cid])));
      });

      $.#mergeInto(claim, Type.list(claimedAdds), claimDrops);
    }
  }

  // Merges what the live connection sends into the entries and into every claim. The connection
  // speaks for the tab whatever page is mounted, so the page a claim is mounted with keeps it -
  // unlike a command's reply, which speaks for the page that sent the command.
  static mergeStreamed(adds, drops) {
    $.merge(adds, drops);

    for (const claim of $.claims) {
      $.#mergeInto(claim, adds, drops);
    }
  }

  // Puts the receipts the live connection renewed into the entries, and into every claim that
  // holds their keys. A claim lacking a key leaves it out: the connection renews what it was
  // presented or bound, which can be a receipt a late reply of the left page added after the
  // request was sent.
  static refreshStreamed(refreshed) {
    $.merge(refreshed, Type.list());

    for (const claim of $.claims) {
      for (const triple of Type.listItems(refreshed)) {
        const [channel, cid] = Type.tupleToArray(triple);
        const encodedKey = Type.encodeMapKey(Type.tuple([channel, cid]));

        if (claim.has(encodedKey)) {
          claim.set(encodedKey, triple);
        }
      }
    }
  }

  // Replaces `entries` with a fresh Map built from the given iterable of
  // [encodedKey, triple] pairs. Used by the page-snapshot restore path to
  // reinstate the registry after history navigation when bfcache did not
  // preserve the JS context. Mirrors `ComponentRegistry.populate/1`; the
  // iterable accepts whatever `Serializer.serialize` → `Deserializer.deserialize`
  // produces for the save-side `Array.from(entries.entries())` form.
  //
  // The keys are computed from the triples rather than taken from the pairs: a
  // snapshot stored by an earlier release holds keys in that release's
  // encoding, and an entry kept under one of those would never be found again.
  static populate(entries) {
    $.entries = new Map();

    for (const [_encodedKey, triple] of entries) {
      const [channel, cid] = Type.tupleToArray(triple);
      const encodedKey = Type.encodeMapKey(Type.tuple([channel, cid]));
      $.entries.set(encodedKey, triple);
    }
  }

  static releaseClaim(claim) {
    $.claims.delete(claim);
  }

  // Called by a mount: no page fetched before it is mounted after it.
  static releaseClaims() {
    $.claims.clear();
  }

  static #mergeInto(entries, adds, drops) {
    for (const drop of Type.listItems(drops)) {
      entries.delete(Type.encodeMapKey(drop));
    }

    for (const triple of Type.listItems(adds)) {
      const [channel, cid] = Type.tupleToArray(triple);
      const encodedKey = Type.encodeMapKey(Type.tuple([channel, cid]));
      entries.set(encodedKey, triple);
    }
  }
}

const $ = SubscriptionReceiptRegistry;
