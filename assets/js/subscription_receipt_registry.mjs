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

  // The id of the last subscription granted from outside a handler that the live connection told of,
  // and the handshake id of the stream it came on. Ids are comparable only within one stream.
  static lastGrantId = 0;
  static streamHandshakeId = null;

  // What is known of each claim besides its receipts:
  // - claimedKeys: the keys it held when it was taken, which the page request's adds and drops were
  //   worked out from (see `mergeReply/3`)
  // - droppedKeys: the keys the live connection dropped since, whose receipts in the page's answer
  //   can be dead (see `mount/3`)
  // - grantedKeys: the keys the live connection granted since, which the page's switch leaves bound
  //   on the server (see `mount/3`)
  // - lastGrant: the last grant the tab had heard of when it was taken (see `lastGrant/0`)
  // - renewableKeys: the claimed keys the live connection dropped since, and no command's reply
  //   dropped after that, whose receipts it can renew (see `refreshStreamed/1`)
  static #claimStates = new WeakMap();

  // A copy of the entries, which a page request claims and the page's mount starts the registry
  // from (see PageMount.#mount). Kept in `claims` until the next mount, or until the request
  // brings no page, so that what the live connection sends meanwhile goes into it too (see
  // `mergeStreamed/2` and `refreshStreamed/1`).
  //
  // A request that goes on with the navigation of an earlier one, as after a redirect, gives that
  // one's claim, which is released here. What was granted or dropped during the earlier request
  // counts as granted or dropped during this one, unless the stream was opened again since. The
  // receipts of the granted keys are taken over too, since the entries can have lost one to a drop
  // that the server refused (see `mergeReply/3`). A granted key with no receipt left in that claim
  // is left out: a handshake removed it after a change of user (see Sse.#dropRefusedReceipts).
  static claim(previousClaim = null) {
    const claim = new Map($.entries);
    const previous = $.#claimStates.get(previousClaim);

    const continues =
      previous !== undefined &&
      previous.lastGrant?.handshakeId === $.lastGrant()?.handshakeId;

    const grantedKeys = continues
      ? [...previous.grantedKeys].filter((key) => previousClaim.has(key))
      : [];

    $.#claimStates.set(claim, {
      claimedKeys: new Set(claim.keys()),
      droppedKeys: new Set(continues ? previous.droppedKeys : []),
      grantedKeys: new Set(grantedKeys),
      lastGrant: continues ? previous.lastGrant : $.lastGrant(),
      renewableKeys: new Set(),
    });

    for (const key of grantedKeys) {
      if (!claim.has(key)) {
        claim.set(key, previousClaim.get(key));
      }
    }

    $.releaseClaim(previousClaim);
    $.claims.add(claim);

    return claim;
  }

  // Whether the registry holds a receipt for the given Hologram-typed channel and cid.
  static has(channel, cid) {
    return $.entries.has(Type.encodeMapKey(Type.tuple([channel, cid])));
  }

  // What a request that switches the tab's subscriptions tells the server, so that the ones granted
  // later, which the request can't name, stay bound. Null before the first stream opens.
  static lastGrant() {
    return $.streamHandshakeId === null
      ? null
      : {handshakeId: $.streamHandshakeId, id: $.lastGrantId};
  }

  static lastGrantOf(claim) {
    return $.#claimStates.get(claim)?.lastGrant ?? null;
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
      const {claimedKeys, renewableKeys} = $.#claimStates.get(claim);

      const claimedAdds = Type.listToArray(adds).filter((triple) => {
        const [channel, cid] = Type.tupleToArray(triple);
        return claimedKeys.has(Type.encodeMapKey(Type.tuple([channel, cid])));
      });

      $.#mergeInto(claim, Type.list(claimedAdds), claimDrops);
      $.#forgetGrants(claim, claimDrops);

      for (const drop of Type.listItems(claimDrops)) {
        renewableKeys.delete(Type.encodeMapKey(drop));
      }
    }
  }

  // Merges what the live connection sends into the entries and into every claim. The connection
  // speaks for the tab whatever page is mounted, so the page a claim is mounted with keeps it -
  // unlike a command's reply, which speaks for the page that sent the command. The adds are
  // subscriptions granted from outside a handler, and come with the id of the grant and the handshake
  // id of the stream that told of it. A stream being replaced can still tell of one once the new
  // stream has opened, and its receipts are kept, but the server no longer knows the grant (see
  // `startStream/1`). With `isRetired` the adds come from a stream being replaced, which can sign
  // them for the previous user, so they don't replace a receipt there is.
  static mergeStreamed(
    adds,
    drops,
    grantId = null,
    handshakeId = $.streamHandshakeId,
    isRetired = false,
  ) {
    const isCurrentStream = handshakeId === $.streamHandshakeId;

    const mergeInto = (entries) => {
      const mergedAdds = isRetired
        ? Type.listToArray(adds).filter(
            (triple) => !entries.has($.#encodeKey(triple)),
          )
        : Type.listToArray(adds);

      $.#mergeInto(entries, Type.list(mergedAdds), drops);
    };

    mergeInto($.entries);

    if (isCurrentStream && grantId !== null) {
      $.lastGrantId = grantId;
    }

    for (const claim of $.claims) {
      mergeInto(claim);
      $.#forgetGrants(claim, drops);

      const {claimedKeys, droppedKeys, grantedKeys, renewableKeys} =
        $.#claimStates.get(claim);

      for (const drop of Type.listItems(drops)) {
        const encodedKey = Type.encodeMapKey(drop);
        droppedKeys.add(encodedKey);

        if (claimedKeys.has(encodedKey)) {
          renewableKeys.add(encodedKey);
        }
      }

      // Only the current stream's grants are ones the server still knows.
      if (!isCurrentStream) continue;

      for (const triple of Type.listItems(adds)) {
        const encodedKey = $.#encodeKey(triple);

        droppedKeys.delete(encodedKey);
        grantedKeys.add(encodedKey);
      }
    }
  }

  // Starts the entries from the claim of the mounted page's request, and merges the page's adds and
  // drops. A drop of a key granted since the claim is left out: the page's answer was worked out
  // before the grant, and the server keeps the subscription. A page that comes with no claim, as on
  // a document load, merges into the entries there are.
  //
  // Returns whether the page added a receipt for a key the live connection dropped since the claim.
  // The receipt is dead when the page's answer was worked out before the subscription was removed,
  // and valid when the page subscribed after that. Only the server can tell.
  static mount(claim, adds, drops) {
    if (!claim) {
      $.merge(adds, drops);
      return false;
    }

    const claimState = $.#claimStates.get(claim);
    const droppedKeys = claimState?.droppedKeys;
    const grantedKeys = claimState?.grantedKeys;

    const keptDrops = Type.listToArray(drops).filter(
      (drop) => !grantedKeys?.has(Type.encodeMapKey(drop)),
    );

    $.populate(claim);
    $.merge(adds, Type.list(keptDrops));

    return Type.listToArray(adds).some(
      (triple) => droppedKeys?.has($.#encodeKey(triple)) === true,
    );
  }

  // Puts the receipts the live connection renewed into the entries, and into every claim that
  // holds their keys. A claim lacking a key leaves it out: the connection renews what it was
  // presented or bound, which can be a receipt a late reply of the left page added after the
  // request was sent.
  //
  // A claim that held the key when it was taken, and lost it to a drop of the connection, takes the
  // receipt too: the connection renews a key it dropped once the tab subscribed again, and the page's
  // answer adds no receipt for a key the claim held. When the page doesn't have the subscription, its
  // answer drops the key. The key still counts as dropped, since a receipt in the page's answer can
  // be dead all the same. Once a command's reply dropped the key too, the receipt is left out: it can
  // be from before the command, and a command that subscribes again brings a receipt in its reply.
  static refreshStreamed(refreshed) {
    $.merge(refreshed, Type.list());

    for (const claim of $.claims) {
      const {renewableKeys} = $.#claimStates.get(claim);

      for (const triple of Type.listItems(refreshed)) {
        const encodedKey = $.#encodeKey(triple);

        if (claim.has(encodedKey) || renewableKeys.has(encodedKey)) {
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

  // Called once a new stream has opened. The server keeps nothing of what the previous stream
  // granted, so the claims don't either. The dropped keys stay: a receipt that is dead is so on
  // every stream.
  static startStream(handshakeId) {
    $.lastGrantId = 0;
    $.streamHandshakeId = handshakeId;

    for (const claim of $.claims) {
      $.#claimStates.get(claim).grantedKeys.clear();
    }
  }

  // The encoded {channel, cid} key of a {channel, cid, token} triple.
  static #encodeKey(triple) {
    return Type.encodeMapKey(Type.tuple(Type.tupleToArray(triple).slice(0, 2)));
  }

  // The server forgets the grant of a key it drops.
  static #forgetGrants(claim, drops) {
    const {grantedKeys} = $.#claimStates.get(claim);

    for (const drop of Type.listItems(drops)) {
      grantedKeys.delete(Type.encodeMapKey(drop));
    }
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
