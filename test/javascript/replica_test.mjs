"use strict";

import {assert} from "./support/helpers.mjs";

import Replica from "../../assets/js/replica.mjs";

describe("Replica", () => {
  const fresh = {id: "replica-fresh", token: "token-fresh"};
  const stored = {id: "replica-stored", token: "token-stored"};

  // Module state, so it is dropped on both sides: a pair left behind here would be the identity
  // whatever suite runs next presents.
  beforeEach(() => {
    Replica.reset();
  });

  afterEach(() => {
    Replica.reset();
  });

  describe("adopt()", () => {
    it("puts the given pair in use", () => {
      Replica.adopt(stored);

      assert.equal(Replica.id, "replica-stored");
      assert.equal(Replica.token, "token-stored");
    });
  });

  describe("current()", () => {
    it("answers the pair in use", () => {
      Replica.adopt(stored);

      assert.deepStrictEqual(Replica.current(), {
        id: "replica-stored",
        token: "token-stored",
      });
    });
  });

  describe("offer()", () => {
    it("adopts the offered pair when none is in use", () => {
      Replica.offer(fresh);

      assert.equal(Replica.id, "replica-fresh");
      assert.equal(Replica.token, "token-fresh");
    });

    it("keeps the pair in use and remembers the offer", () => {
      Replica.adopt(stored);
      Replica.offer(fresh);

      assert.equal(Replica.id, "replica-stored");
      assert.deepStrictEqual(Replica.fresh, fresh);
    });

    it("keeps nothing in use when the page emitted no pair", () => {
      Replica.offer({id: undefined, token: undefined});

      assert.isNull(Replica.id);
      assert.isNull(Replica.token);
    });
  });

  describe("refresh()", () => {
    it("switches to the offered pair and answers true", () => {
      Replica.adopt(stored);
      Replica.offer(fresh);

      assert.isTrue(Replica.refresh());
      assert.equal(Replica.id, "replica-fresh");
      assert.equal(Replica.token, "token-fresh");
    });

    it("answers false when the offered pair is already in use", () => {
      Replica.offer(fresh);

      assert.isFalse(Replica.refresh());
      assert.equal(Replica.id, "replica-fresh");
    });

    it("answers false when nothing was offered", () => {
      Replica.adopt(stored);

      assert.isFalse(Replica.refresh());
      assert.equal(Replica.id, "replica-stored");
    });
  });

  describe("keepFresh()", () => {
    it("keeps the pair as the fresh one, not in use", () => {
      Replica.adopt(stored);
      Replica.keepFresh(fresh);

      assert.deepStrictEqual(Replica.fresh, fresh);
      assert.deepStrictEqual(Replica.current(), stored);
    });
  });

  describe("takeSpare()", () => {
    beforeEach(() => {
      Replica.adopt(stored);
    });

    it("hands over the pair a handshake minted, once", () => {
      Replica.keepFresh(fresh);

      assert.deepStrictEqual(Replica.takeSpare(), fresh);
      assert.isNull(Replica.takeSpare());
      assert.deepStrictEqual(Replica.current(), stored);
    });

    it("hands over the next pair a handshake mints", () => {
      const next = {id: "replica-next", token: "token-next"};

      Replica.keepFresh(fresh);
      Replica.takeSpare();
      Replica.keepFresh(next);

      assert.deepStrictEqual(Replica.takeSpare(), next);
    });

    it("leaves refresh() nothing to switch to", () => {
      Replica.keepFresh(fresh);
      Replica.takeSpare();

      assert.isFalse(Replica.refresh());
      assert.deepStrictEqual(Replica.current(), stored);
    });

    it("answers null when nothing was handed to the tab", () => {
      assert.isNull(Replica.takeSpare());
    });

    it("answers null when the fresh pair was let go of", () => {
      Replica.keepFresh(fresh);
      Replica.fresh = null;

      assert.isNull(Replica.takeSpare());
    });

    // A browser can hand the same cached page to another tab, which could number batches under it.
    it("never hands over the page's pair", () => {
      Replica.offer(fresh);

      assert.isNull(Replica.takeSpare());
      assert.deepStrictEqual(Replica.fresh, fresh);
    });

    it("never hands over the page's pair offered after a handshake's", () => {
      Replica.keepFresh({id: "replica-handshake", token: "token-handshake"});
      Replica.offer(fresh);

      assert.isNull(Replica.takeSpare());
    });

    it("answers null when the fresh pair is in use", () => {
      Replica.keepFresh(fresh);
      Replica.refresh();

      assert.isNull(Replica.takeSpare());
    });

    // Numbers may be spent under it.
    it("answers null when the fresh pair was in use before", () => {
      Replica.keepFresh(fresh);
      Replica.refresh();
      Replica.adopt(stored);

      assert.isNull(Replica.takeSpare());
    });
  });

  describe("requestFresh()", () => {
    it("marks the tab as waiting for a fresh pair, until a handshake brings one", () => {
      Replica.requestFresh();
      assert.isTrue(Replica.awaitingFresh);

      Replica.keepFresh(fresh);
      assert.isFalse(Replica.awaitingFresh);
    });
  });

  describe("requestOwn()", () => {
    it("marks the tab as waiting for a pair", () => {
      Replica.requestOwn();

      assert.isTrue(Replica.awaitingOwn);
    });
  });

  describe("refuseMint()", () => {
    it("ends the asking for good", () => {
      Replica.requestOwn();
      Replica.refuseMint();

      assert.isFalse(Replica.awaitingOwn);
      assert.isTrue(Replica.mintRefused);
    });

    it("does nothing in a tab that wasn't asking", () => {
      Replica.refuseMint();

      assert.isFalse(Replica.mintRefused);
    });

    // Two handshakes can overlap, both showing the stored pair.
    it("ignores a refusal of a pair the tab has moved on from", () => {
      Replica.offer({id: "r-page", token: "statement-page"});
      Replica.adopt({id: "r-stored", token: "statement-stored"});
      Replica.requestOwn();

      Replica.refuseMint("r-stored");
      Replica.refuseMint("r-stored");

      assert.equal(Replica.id, "r-page");
      assert.isTrue(Replica.awaitingOwn);
      assert.isFalse(Replica.mintRefused);

      Replica.refuseMint("r-page");

      assert.isFalse(Replica.awaitingOwn);
      assert.isTrue(Replica.mintRefused);
    });

    // The refused pair can be a stored one from a session that has ended.
    it("gives the page's own pair a turn first", () => {
      Replica.offer({id: "r-page", token: "statement-page"});
      Replica.adopt({id: "r-stored", token: "statement-stored"});
      Replica.requestOwn();

      Replica.refuseMint();

      assert.equal(Replica.id, "r-page");
      assert.isTrue(Replica.awaitingOwn);
      assert.isFalse(Replica.mintRefused);

      Replica.refuseMint();

      assert.isFalse(Replica.awaitingOwn);
      assert.isTrue(Replica.mintRefused);
    });

    it("can still take a pair afterwards", () => {
      Replica.requestOwn();
      Replica.refuseMint();

      assert.isTrue(Replica.takeMinted({id: "r-minted", token: "statement"}));

      assert.equal(Replica.id, "r-minted");
      assert.isFalse(Replica.mintRefused);
      assert.isTrue(Replica.minted);
    });
  });

  describe("withoutIdentity()", () => {
    it("is false for a tab with a pair to send under", () => {
      assert.isFalse(Replica.withoutIdentity());
    });

    it("is true while asking", () => {
      Replica.requestOwn();

      assert.isTrue(Replica.withoutIdentity());
    });

    it("is true once refused", () => {
      Replica.requestOwn();
      Replica.refuseMint();

      assert.isTrue(Replica.withoutIdentity());
    });

    it("is false once the pair has arrived", () => {
      Replica.requestOwn();
      Replica.takeMinted({id: "r-minted", token: "statement"});

      assert.isFalse(Replica.withoutIdentity());
    });
  });

  describe("takeMinted()", () => {
    const minted = {id: "replica-minted", token: "token-minted"};

    it("puts the pair in use and stops waiting", () => {
      Replica.offer(fresh);
      Replica.requestOwn();

      assert.isTrue(Replica.takeMinted(minted));
      assert.deepStrictEqual(Replica.current(), minted);
      assert.isFalse(Replica.awaitingOwn);
    });

    // A browser can hand the same cached page to another tab, so the page's pair is not safe to go
    // back to.
    it("leaves refresh() no way back to the page's pair", () => {
      Replica.offer(fresh);
      Replica.requestOwn();
      Replica.takeMinted(minted);

      assert.isFalse(Replica.refresh());
      assert.deepStrictEqual(Replica.current(), minted);
    });

    // Two handshakes can be out at once, and numbers may already be spent under the first pair.
    it("passes over a pair when the tab is not waiting for one", () => {
      Replica.offer(fresh);

      assert.isFalse(Replica.takeMinted(minted));
      assert.deepStrictEqual(Replica.current(), fresh);
    });

    it("keeps waiting when the handshake brought no pair", () => {
      Replica.offer(fresh);
      Replica.requestOwn();

      assert.isFalse(Replica.takeMinted(undefined));
      assert.isTrue(Replica.awaitingOwn);
      assert.deepStrictEqual(Replica.current(), fresh);
    });
  });

  describe("adoptOwn()", () => {
    const own = {id: "replica-own", token: "token-own"};

    it("puts the pair in use and stops waiting", () => {
      Replica.requestOwn();
      Replica.adoptOwn(own);

      assert.deepStrictEqual(Replica.current(), own);
      assert.isFalse(Replica.awaitingOwn);
    });

    // Its batches are numbered under it as under one the tab asked for.
    it("counts the pair as minted for this tab", () => {
      Replica.adoptOwn(own);

      assert.isTrue(Replica.minted);
    });

    // A browser can hand the same cached page to another tab, so the page's pair is not safe to go
    // back to.
    it("leaves refresh() no way back to the page's pair", () => {
      Replica.offer(fresh);
      Replica.requestOwn();
      Replica.adoptOwn(own);

      assert.isFalse(Replica.refresh());
      assert.deepStrictEqual(Replica.current(), own);
    });

    it("leaves the pair a handshake minted no spare once it's in use", () => {
      Replica.keepFresh(own);
      Replica.adoptOwn(Replica.fresh);

      assert.deepStrictEqual(Replica.current(), own);
      assert.isNull(Replica.fresh);
      assert.isFalse(Replica.freshIsSpare);
      assert.isNull(Replica.takeSpare());
    });

    it("ends a refusal", () => {
      Replica.requestOwn();
      Replica.refuseMint();
      Replica.adoptOwn(own);

      assert.isFalse(Replica.withoutIdentity());
    });
  });

  // Both were about the user the tab followed away from.
  describe("endMint()", () => {
    it("stops waiting for a pair", () => {
      Replica.requestOwn();
      Replica.endMint();

      assert.isFalse(Replica.awaitingOwn);
    });

    it("forgets a pair minted for the tab", () => {
      Replica.adoptOwn({id: "replica-own", token: "token-own"});
      Replica.endMint();

      assert.isFalse(Replica.minted);
    });

    it("forgets a refusal", () => {
      Replica.requestOwn();
      Replica.refuseMint();
      Replica.endMint();

      assert.isFalse(Replica.withoutIdentity());
    });
  });

  it("reset() stops waiting for a pair", () => {
    Replica.requestFresh();
    Replica.requestOwn();
    Replica.reset();

    assert.isFalse(Replica.awaitingFresh);
    assert.isFalse(Replica.awaitingOwn);
  });
});
