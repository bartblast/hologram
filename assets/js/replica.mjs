"use strict";

// Which identity this browser presents when it writes and when it connects.
//
// A replica is one browser's copy of the data, and the server mints its identity: an id and a
// signed statement of whom that id belongs to, emitted into every initial page render. So every
// page load OFFERS a fresh pair, and a browser that already remembers one ignores the offer -
// re-minting per load would abandon the numbering its batches are identified by, and no frame would
// name a batch an earlier load sent.
//
// The offer is kept rather than dropped, because it is the recovery. A remembered statement stops
// verifying when the session it was bound to is gone, or after the server's signing key is
// rotated, and the server refuses such a batch outright - at which point the pair this page was
// handed is exactly the fresh, valid one to switch to, and it is already here. Each handshake of the
// stream offers one too, minted for the session as it stands (see DataLayer.takeHandshake).
export default class Replica {
  // The pair last offered, by the page or a handshake, held whether or not it is the one in use.
  static fresh = null;

  // Whether the fresh pair is one a handshake minted for this tab, never put in use (see takeSpare).
  static freshIsSpare = false;

  static id = null;

  // The user the pair in use was taken up for, once this document's restore has said (see
  // Durability.restore). An owner can be null, for a visitor, so undefined is "not said yet".
  static owner = undefined;

  static token = null;

  // Whether this tab is waiting for a handshake to bring a fresh pair (see requestFresh).
  static awaitingFresh = false;

  // Whether this tab is waiting for a handshake to bring it a pair of its own (see requestOwn).
  static awaitingOwn = false;

  // Whether the pair in use is one the server minted for this tab alone.
  static minted = false;

  // Whether the server refused to mint one, because the pair this tab showed it no longer holds
  // for whoever is signed in (see refuseMint).
  static mintRefused = false;

  static adopt(replica) {
    if (replica.id === Replica.fresh?.id) {
      Replica.freshIsSpare = false;
    }

    Replica.id = replica.id;
    Replica.token = replica.token;
  }

  // The pair in use, as one value - what gets written down, and what a batch presents.
  static current() {
    return {id: Replica.id, token: Replica.token};
  }

  // Keeps the pair a handshake minted for this tab as the fresh one (see DataLayer.takeHandshake).
  static keepFresh(replica) {
    Replica.awaitingFresh = false;
    Replica.fresh = {id: replica.id, token: replica.token};
    Replica.freshIsSpare = true;
  }

  // What the page hands over. Taken into use only when nothing is in use yet, which is a browser
  // that remembers no identity: a first ever visit, or one whose remembered rows and identity were
  // dropped because somebody else is signed in now.
  //
  // A build carrying no data model emits no pair, and normalizing the two halves to nothing keeps
  // "an absent identity is null" true here rather than leaving undefined to travel.
  static offer(replica) {
    Replica.fresh = {id: replica.id ?? null, token: replica.token ?? null};
    Replica.freshIsSpare = false;

    if (Replica.id === null) {
      Replica.adopt(Replica.fresh);
    }
  }

  // Switches to the pair last offered, answering whether there was anywhere to switch TO. No when
  // the offer is already what is in use, since a pair the server just refused cannot be recovered
  // by presenting it again, and no when nothing was offered.
  static refresh() {
    if (!Replica.fresh?.id || Replica.fresh.id === Replica.id) {
      return false;
    }

    Replica.adopt(Replica.fresh);

    return true;
  }

  // Says that the pair in use was refused with none to switch to, so that a handshake that never
  // answers is given up on (see Sse.connect). The next one that answers brings the pair.
  static requestFresh() {
    Replica.awaitingFresh = true;
  }

  // Asks for a pair no other tab can hold, for a tab that counts its batches in memory. The pair in
  // its page can't be that: a browser can serve one cached page to two tabs, or again on Back, and
  // each would count from 1 under it, so the server would refuse one of two batches. The
  // next stream handshake brings the pair, and nothing is sent until it has.
  static requestOwn() {
    Replica.awaitingOwn = true;
  }

  // The pair the server minted, put in use if this tab is still waiting for one, answering whether
  // it was. The page's pair is let go of for good: refresh() going back to it would undo the point
  // of asking.
  static takeMinted(replica) {
    if (!Replica.withoutIdentity() || !replica?.id) {
      return false;
    }

    Replica.awaitingOwn = false;
    Replica.fresh = null;
    Replica.minted = true;
    Replica.mintRefused = false;

    Replica.adopt(replica);

    return true;
  }

  // Hands over a pair to number batches under apart from the pair in use, or null when there's none.
  // Only a pair a handshake minted for this tab, and never one put in use, since numbers may be spent
  // under it. The page's pair is never one: a browser can serve one cached page to two tabs (see
  // requestOwn). Handed over for good, so refresh() can't switch to it.
  static takeSpare() {
    if (!Replica.fresh || !Replica.freshIsSpare) {
      return null;
    }

    const spare = Replica.fresh;

    Replica.fresh = null;
    Replica.freshIsSpare = false;

    return spare;
  }

  // The server won't mint for the owner of the pair this tab showed. A stored pair can simply be
  // stale, from a session that has ended, so the page's own gets a turn. With that refused too,
  // somebody else holds the session: nothing goes out, since the writes this tab holds are its
  // owner's. It stops asking, and later handshakes still show the pair, so it recovers if its owner
  // signs back in.
  //
  // Only a refusal of the pair in use counts. Two handshakes can overlap and both show the stored
  // pair, and the second refusal would otherwise end the asking before the page's pair was tried.
  static refuseMint(presentedId = Replica.id) {
    if (
      !Replica.awaitingOwn ||
      presentedId !== Replica.id ||
      Replica.refresh()
    ) {
      return;
    }

    Replica.awaitingOwn = false;
    Replica.mintRefused = true;
  }

  // Puts in use a pair the server minted for this tab alone, for a tab that waits for one or that is
  // in no group and holds none (see DataLayer.takeHandshake). It counts its batches under it.
  //
  // Any fresh pair is let go of. The page's can be in another tab too, so refresh() must not go back
  // to it, and the pair now in use is no spare. With none left, a refusal of this one asks the next
  // handshake for another (see Batches.flush).
  static adoptOwn(replica) {
    Replica.awaitingOwn = false;
    Replica.fresh = null;
    Replica.freshIsSpare = false;
    Replica.minted = true;
    Replica.mintRefused = false;

    Replica.adopt(replica);
  }

  // Forgets the pair this tab asked for, and any refusal of it, for a tab that followed a change of
  // user: both were about the previous owner (see DataLayer.followIdentity).
  static endMint() {
    Replica.awaitingOwn = false;
    Replica.minted = false;
    Replica.mintRefused = false;
  }

  // Whether this tab has no pair it may send under, for now or for good.
  static withoutIdentity() {
    return Replica.awaitingOwn || Replica.mintRefused;
  }

  static reset() {
    Replica.awaitingFresh = false;
    Replica.awaitingOwn = false;
    Replica.fresh = null;
    Replica.freshIsSpare = false;
    Replica.id = null;
    Replica.minted = false;
    Replica.mintRefused = false;
    Replica.owner = undefined;
    Replica.token = null;
  }
}
