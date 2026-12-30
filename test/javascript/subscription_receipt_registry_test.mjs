"use strict";

import {
  assert,
  defineRuntimeGlobals,
  encodedSubscriptionReceiptKey,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import SubscriptionReceiptRegistry from "../../assets/js/subscription_receipt_registry.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("SubscriptionReceiptRegistry", () => {
  const receipt = (channel, cid, token) =>
    Type.tuple([channel, Type.bitstring(cid), Type.bitstring(token)]);

  const key = (channel, cid) => Type.tuple([channel, Type.bitstring(cid)]);

  const reset = () => {
    SubscriptionReceiptRegistry.entries.clear();
    SubscriptionReceiptRegistry.releaseClaims();
    SubscriptionReceiptRegistry.lastGrantId = 0;
    SubscriptionReceiptRegistry.streamHandshakeId = null;
  };

  beforeEach(reset);

  afterEach(reset);

  describe("claim()", () => {
    it("returns a copy of the entries that later changes to them leave alone", () => {
      const triple = receipt(Type.atom("room_a"), "page", "token-a");
      SubscriptionReceiptRegistry.merge(Type.list([triple]), Type.list());

      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_b"), "page", "token-b")]),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.deepStrictEqual(Array.from(claim.entries()), [
        [encodedSubscriptionReceiptKey(Type.atom("room_a"), "page"), triple],
      ]);
    });

    it("keeps the copy among the claims", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      assert.isTrue(SubscriptionReceiptRegistry.claims.has(claim));
    });
  });

  describe("claim() for a request that goes on with an earlier one's navigation", () => {
    const channel = Type.atom("room_a");

    const grant = (grantId) =>
      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([receipt(channel, "page", "token-a")]),
        Type.list(),
        grantId,
      );

    const mountAdding = (claim) =>
      SubscriptionReceiptRegistry.mount(
        claim,
        Type.list([receipt(channel, "page", "token-b")]),
        Type.list(),
      );

    const mountDropping = (claim) =>
      SubscriptionReceiptRegistry.mount(
        claim,
        Type.list(),
        Type.list([key(channel, "page")]),
      );

    beforeEach(() => SubscriptionReceiptRegistry.startStream("handshake-1"));

    it("releases the earlier claim", () => {
      const previous = SubscriptionReceiptRegistry.claim();
      const claim = SubscriptionReceiptRegistry.claim(previous);

      assert.deepStrictEqual([...SubscriptionReceiptRegistry.claims], [claim]);
    });

    it("takes over the earlier claim's last grant and granted keys", () => {
      const first = SubscriptionReceiptRegistry.claim();
      grant(7);

      const second = SubscriptionReceiptRegistry.claim(first);
      const third = SubscriptionReceiptRegistry.claim(second);

      assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrantOf(third), {
        handshakeId: "handshake-1",
        id: 0,
      });

      mountDropping(third);

      assert.isTrue(
        SubscriptionReceiptRegistry.has(channel, Type.bitstring("page")),
      );
    });

    // A command's reply whose drop the server refused, as the tab's page had moved on.
    it("takes over the receipt of a granted key that the entries lost to a refused drop", () => {
      const first = SubscriptionReceiptRegistry.claim();
      grant(7);

      SubscriptionReceiptRegistry.mergeReply(
        Type.list(),
        Type.list([key(channel, "page")]),
        true,
      );

      mountDropping(SubscriptionReceiptRegistry.claim(first));

      assert.isTrue(
        SubscriptionReceiptRegistry.has(channel, Type.bitstring("page")),
      );
    });

    // A handshake after a change of user removes the receipts the server refused, before its stream
    // opens (see Sse.#dropRefusedReceipts).
    it("leaves out a granted key whose receipt was removed from the earlier claim", () => {
      const first = SubscriptionReceiptRegistry.claim();
      grant(7);

      const encodedKey = encodedSubscriptionReceiptKey(channel, "page");
      SubscriptionReceiptRegistry.entries.delete(encodedKey);
      first.delete(encodedKey);

      const second = SubscriptionReceiptRegistry.claim(first);

      assert.isFalse(second.has(encodedKey));

      SubscriptionReceiptRegistry.mount(second, Type.list(), Type.list());

      assert.isFalse(
        SubscriptionReceiptRegistry.has(channel, Type.bitstring("page")),
      );
    });

    it("takes over the keys the stream dropped", () => {
      const first = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list(),
        Type.list([key(channel, "page")]),
      );

      const second = SubscriptionReceiptRegistry.claim(first);
      const third = SubscriptionReceiptRegistry.claim(second);

      assert.isTrue(mountAdding(third));
    });

    it("doesn't take over the keys dropped by a stream that was replaced since", () => {
      const first = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list(),
        Type.list([key(channel, "page")]),
      );

      SubscriptionReceiptRegistry.startStream("handshake-2");

      const second = SubscriptionReceiptRegistry.claim(first);

      assert.isFalse(mountAdding(second));
    });

    it("takes over neither the last grant nor the granted keys when the stream was opened again since", () => {
      const first = SubscriptionReceiptRegistry.claim();
      grant(7);
      SubscriptionReceiptRegistry.startStream("handshake-2");
      grant(3);

      const second = SubscriptionReceiptRegistry.claim(first);

      assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrantOf(second), {
        handshakeId: "handshake-2",
        id: 3,
      });

      mountDropping(second);

      assert.isFalse(
        SubscriptionReceiptRegistry.has(channel, Type.bitstring("page")),
      );
    });
  });

  describe("lastGrant()", () => {
    it("is null before the first stream", () => {
      assert.isNull(SubscriptionReceiptRegistry.lastGrant());
    });

    it("names the stream and the last grant it told of", () => {
      SubscriptionReceiptRegistry.startStream("handshake-1");

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([receipt(Type.atom("room_a"), "page", "token-a")]),
        Type.list(),
        7,
      );

      assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrant(), {
        handshakeId: "handshake-1",
        id: 7,
      });
    });

    it("isn't moved by a streamed drop", () => {
      SubscriptionReceiptRegistry.startStream("handshake-1");
      SubscriptionReceiptRegistry.lastGrantId = 7;

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.equal(SubscriptionReceiptRegistry.lastGrant().id, 7);
    });
  });

  describe("mount()", () => {
    const channel = Type.atom("room_a");
    const older = receipt(channel, "page", "token-old");
    const newer = receipt(channel, "page", "token-new");
    const drops = Type.list([key(channel, "page")]);

    const isHeld = () =>
      SubscriptionReceiptRegistry.has(channel, Type.bitstring("page"));

    beforeEach(() => {
      SubscriptionReceiptRegistry.startStream("handshake-1");
      SubscriptionReceiptRegistry.merge(Type.list([older]), Type.list());
    });

    it("drops a key granted before the claim", () => {
      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([newer]),
        Type.list(),
        7,
      );

      const claim = SubscriptionReceiptRegistry.claim();
      SubscriptionReceiptRegistry.mount(claim, Type.list(), drops);

      assert.isFalse(isHeld());
    });

    it("keeps a key granted since the claim that the page drops", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([newer]),
        Type.list(),
        7,
      );

      SubscriptionReceiptRegistry.mount(claim, Type.list(), drops);

      assert.deepStrictEqual(
        [...SubscriptionReceiptRegistry.entries.values()],
        [newer],
      );
    });

    it("drops a key granted since the claim and then dropped by the stream", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([newer]),
        Type.list(),
        7,
      );

      SubscriptionReceiptRegistry.mergeStreamed(Type.list(), drops);

      // Back in the claim, but not by a grant.
      SubscriptionReceiptRegistry.mergeReply(Type.list([older]), Type.list());

      SubscriptionReceiptRegistry.mount(claim, Type.list(), drops);

      assert.isFalse(isHeld());
    });

    it("drops a key granted since the claim and then dropped by a command's reply", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([newer]),
        Type.list(),
        7,
      );

      SubscriptionReceiptRegistry.mergeReply(Type.list(), drops);
      SubscriptionReceiptRegistry.mergeReply(Type.list([older]), Type.list());

      SubscriptionReceiptRegistry.mount(claim, Type.list(), drops);

      assert.isFalse(isHeld());
    });

    it("drops a key granted on a stream that was replaced since", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([newer]),
        Type.list(),
        7,
      );

      SubscriptionReceiptRegistry.startStream("handshake-2");
      SubscriptionReceiptRegistry.mount(claim, Type.list(), drops);

      assert.isFalse(isHeld());
    });

    it("merges into the entries when there is no claim", () => {
      const added = receipt(Type.atom("room_b"), "page", "token-b");

      SubscriptionReceiptRegistry.mount(null, Type.list([added]), Type.list());

      assert.deepStrictEqual(
        [...SubscriptionReceiptRegistry.entries.values()],
        [older, added],
      );
    });

    describe("return value", () => {
      const mountAdding = (claim) =>
        SubscriptionReceiptRegistry.mount(
          claim,
          Type.list([newer]),
          Type.list(),
        );

      const streamDrop = () =>
        SubscriptionReceiptRegistry.mergeStreamed(Type.list(), drops);

      it("is true when the page adds a receipt for a key the stream dropped since the claim", () => {
        const claim = SubscriptionReceiptRegistry.claim();
        streamDrop();

        assert.isTrue(mountAdding(claim));
        assert.isTrue(isHeld());
      });

      it("is true also when the stream was opened again after the drop", () => {
        const claim = SubscriptionReceiptRegistry.claim();
        streamDrop();
        SubscriptionReceiptRegistry.startStream("handshake-2");

        assert.isTrue(mountAdding(claim));
      });

      it("is false when the stream dropped nothing", () => {
        const claim = SubscriptionReceiptRegistry.claim();

        assert.isFalse(mountAdding(claim));
      });

      it("is false when the stream dropped the key before the claim", () => {
        streamDrop();
        const claim = SubscriptionReceiptRegistry.claim();

        assert.isFalse(mountAdding(claim));
      });

      it("is false when the page adds receipts only for other keys", () => {
        const claim = SubscriptionReceiptRegistry.claim();
        streamDrop();

        const isDoubtful = SubscriptionReceiptRegistry.mount(
          claim,
          Type.list([receipt(Type.atom("room_b"), "page", "token-b")]),
          Type.list(),
        );

        assert.isFalse(isDoubtful);
      });

      it("is false when the stream granted the key again after the drop", () => {
        const claim = SubscriptionReceiptRegistry.claim();
        streamDrop();

        SubscriptionReceiptRegistry.mergeStreamed(
          Type.list([older]),
          Type.list(),
          7,
        );

        assert.isFalse(mountAdding(claim));
      });

      it("is false when a command's reply dropped the key", () => {
        const claim = SubscriptionReceiptRegistry.claim();
        SubscriptionReceiptRegistry.mergeReply(Type.list(), drops);

        assert.isFalse(mountAdding(claim));
      });

      it("is false when there is no claim", () => {
        streamDrop();

        assert.isFalse(mountAdding(null));
      });
    });
  });

  describe("startStream()", () => {
    it("starts the grant ids afresh", () => {
      SubscriptionReceiptRegistry.startStream("handshake-1");
      SubscriptionReceiptRegistry.lastGrantId = 7;
      SubscriptionReceiptRegistry.startStream("handshake-2");

      assert.deepStrictEqual(SubscriptionReceiptRegistry.lastGrant(), {
        handshakeId: "handshake-2",
        id: 0,
      });
    });
  });

  describe("mergeStreamed()", () => {
    const encodedKeyA = () =>
      encodedSubscriptionReceiptKey(Type.atom("room_a"), "page");

    const encodedKeyB = () =>
      encodedSubscriptionReceiptKey(Type.atom("room_b"), "page");

    beforeEach(() => {
      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "token-a")]),
        Type.list(),
      );
    });

    it("merges the adds and drops into the entries", () => {
      const added = receipt(Type.atom("room_b"), "page", "token-b");

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([added]),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.deepStrictEqual(Array.from(SubscriptionReceiptRegistry.entries), [
        [encodedKeyB(), added],
      ]);
    });

    it("merges the adds and drops into every claim", () => {
      const claim1 = SubscriptionReceiptRegistry.claim();
      const claim2 = SubscriptionReceiptRegistry.claim();
      const added = receipt(Type.atom("room_b"), "page", "token-b");

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([added]),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.deepStrictEqual(Array.from(claim1), [[encodedKeyB(), added]]);
      assert.deepStrictEqual(Array.from(claim2), [[encodedKeyB(), added]]);
    });

    it("leaves a released claim alone", () => {
      const claim = SubscriptionReceiptRegistry.claim();
      SubscriptionReceiptRegistry.releaseClaim(claim);

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.isTrue(claim.has(encodedKeyA()));
    });

    it("keeps the receipt of a grant another stream than the current one told of, not its id", () => {
      SubscriptionReceiptRegistry.startStream("handshake-2");
      const claim = SubscriptionReceiptRegistry.claim();
      const added = receipt(Type.atom("room_b"), "page", "token-b");

      SubscriptionReceiptRegistry.mergeStreamed(
        Type.list([added]),
        Type.list(),
        7,
        "handshake-1",
      );

      assert.equal(SubscriptionReceiptRegistry.lastGrantId, 0);
      assert.isTrue(claim.has(encodedKeyB()));

      // Not among the claim's granted keys, so the page's answer can drop it.
      SubscriptionReceiptRegistry.mount(
        claim,
        Type.list(),
        Type.list([key(Type.atom("room_b"), "page")]),
      );

      assert.isFalse(SubscriptionReceiptRegistry.entries.has(encodedKeyB()));
    });
  });

  describe("refreshStreamed()", () => {
    const encodedKeyA = () =>
      encodedSubscriptionReceiptKey(Type.atom("room_a"), "page");

    const encodedKeyB = () =>
      encodedSubscriptionReceiptKey(Type.atom("room_b"), "page");

    const freshA = receipt(Type.atom("room_a"), "page", "fresh-a");
    const freshB = receipt(Type.atom("room_b"), "page", "fresh-b");

    it("puts the refreshed receipts into the entries", () => {
      SubscriptionReceiptRegistry.refreshStreamed(Type.list([freshA, freshB]));

      assert.deepStrictEqual(Array.from(SubscriptionReceiptRegistry.entries), [
        [encodedKeyA(), freshA],
        [encodedKeyB(), freshB],
      ]);
    });

    // A key the claim lacks can be one a late reply of the left page added after the request.
    it("puts into a claim only the refreshed receipts whose keys it holds", () => {
      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "stale-a")]),
        Type.list(),
      );

      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.refreshStreamed(Type.list([freshA, freshB]));

      assert.deepStrictEqual(Array.from(claim), [[encodedKeyA(), freshA]]);
    });

    describe("for a key dropped during a page request", () => {
      const dropsA = Type.list([key(Type.atom("room_a"), "page")]);

      const claimHoldingA = () => {
        SubscriptionReceiptRegistry.merge(
          Type.list([receipt(Type.atom("room_a"), "page", "stale-a")]),
          Type.list(),
        );

        return SubscriptionReceiptRegistry.claim();
      };

      const streamDrop = () =>
        SubscriptionReceiptRegistry.mergeStreamed(Type.list(), dropsA);

      const refresh = () =>
        SubscriptionReceiptRegistry.refreshStreamed(Type.list([freshA]));

      it("keeps the refreshed receipt for the page", () => {
        const claim = claimHoldingA();
        streamDrop();
        refresh();
        SubscriptionReceiptRegistry.mount(claim, Type.list(), Type.list());

        assert.deepStrictEqual(
          Array.from(SubscriptionReceiptRegistry.entries),
          [[encodedKeyA(), freshA]],
        );
      });

      it("lets the page drop the refreshed receipt", () => {
        const claim = claimHoldingA();
        streamDrop();
        refresh();
        SubscriptionReceiptRegistry.mount(claim, Type.list(), dropsA);

        assert.equal(SubscriptionReceiptRegistry.entries.size, 0);
      });

      it("still has the page's own receipt checked with the server", () => {
        const claim = claimHoldingA();
        streamDrop();
        refresh();

        const isDoubtful = SubscriptionReceiptRegistry.mount(
          claim,
          Type.list([receipt(Type.atom("room_a"), "page", "page-a")]),
          Type.list(),
        );

        assert.isTrue(isDoubtful);
      });

      it("leaves the claim without a key it didn't hold when it was taken", () => {
        const claim = SubscriptionReceiptRegistry.claim();
        streamDrop();
        refresh();

        assert.equal(claim.size, 0);
      });

      it("leaves the claim without a key that only a command's reply dropped", () => {
        const claim = claimHoldingA();
        SubscriptionReceiptRegistry.mergeReply(Type.list(), dropsA);
        refresh();

        assert.equal(claim.size, 0);
      });

      // The refresh can be from before the command's delete, and its receipt a dead one.
      it("leaves the claim without a key that the stream and then a command's reply dropped", () => {
        const claim = claimHoldingA();
        streamDrop();
        SubscriptionReceiptRegistry.mergeReply(Type.list(), dropsA);
        refresh();

        assert.equal(claim.size, 0);
      });

      it("puts into the claim a key that a command's reply and then the stream dropped", () => {
        const claim = claimHoldingA();
        SubscriptionReceiptRegistry.mergeReply(Type.list(), dropsA);
        streamDrop();
        refresh();

        assert.deepStrictEqual(Array.from(claim), [[encodedKeyA(), freshA]]);
      });

      it("puts into the claim a key whose drop by a command's reply the server refused", () => {
        const claim = claimHoldingA();
        streamDrop();
        SubscriptionReceiptRegistry.mergeReply(Type.list(), dropsA, true);
        refresh();

        assert.deepStrictEqual(Array.from(claim), [[encodedKeyA(), freshA]]);
      });
    });
  });

  describe("has()", () => {
    beforeEach(() => {
      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "token-a")]),
        Type.list(),
      );
    });

    it("is true for a held {channel, cid}", () => {
      assert.isTrue(
        SubscriptionReceiptRegistry.has(
          Type.atom("room_a"),
          Type.bitstring("page"),
        ),
      );
    });

    it("is false for another channel under the same cid", () => {
      assert.isFalse(
        SubscriptionReceiptRegistry.has(
          Type.atom("room_b"),
          Type.bitstring("page"),
        ),
      );
    });

    it("is false for the same channel under another cid", () => {
      assert.isFalse(
        SubscriptionReceiptRegistry.has(
          Type.atom("room_a"),
          Type.bitstring("layout"),
        ),
      );
    });
  });

  describe("mergeReply()", () => {
    const encodedKeyA = () =>
      encodedSubscriptionReceiptKey(Type.atom("room_a"), "page");

    const encodedKeyB = () =>
      encodedSubscriptionReceiptKey(Type.atom("room_b"), "page");

    beforeEach(() => {
      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "token-a")]),
        Type.list(),
      );
    });

    it("merges the adds and drops into the entries", () => {
      const added = receipt(Type.atom("room_b"), "page", "token-b");

      SubscriptionReceiptRegistry.mergeReply(
        Type.list([added]),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.deepStrictEqual(Array.from(SubscriptionReceiptRegistry.entries), [
        [encodedKeyB(), added],
      ]);
    });

    it("merges the drops into every claim, but not an add for a key the claim didn't hold", () => {
      const claim1 = SubscriptionReceiptRegistry.claim();
      const claim2 = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeReply(
        Type.list([receipt(Type.atom("room_b"), "page", "token-b")]),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.equal(claim1.size, 0);
      assert.equal(claim2.size, 0);
    });

    // The server kept the binding, which the page on its way may hold.
    it("merges refused drops into the entries but not into the claims", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.mergeReply(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
        true,
      );

      assert.equal(SubscriptionReceiptRegistry.entries.size, 0);
      assert.deepStrictEqual(Array.from(claim.keys()), [encodedKeyA()]);
    });

    // A command drops the key, then another one adds it back, while the page is on its way.
    it("merges an add into a claim that held its key when it was taken", () => {
      const claim = SubscriptionReceiptRegistry.claim();
      const readded = receipt(Type.atom("room_a"), "page", "token-a2");

      SubscriptionReceiptRegistry.mergeReply(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      SubscriptionReceiptRegistry.mergeReply(Type.list([readded]), Type.list());

      assert.deepStrictEqual(Array.from(claim), [[encodedKeyA(), readded]]);
    });

    it("leaves a released claim alone", () => {
      const claim = SubscriptionReceiptRegistry.claim();
      SubscriptionReceiptRegistry.releaseClaim(claim);

      SubscriptionReceiptRegistry.mergeReply(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.isTrue(claim.has(encodedKeyA()));
    });
  });

  describe("merge() with claims", () => {
    it("leaves the claims alone", () => {
      const claim = SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "token-a")]),
        Type.list(),
      );

      assert.equal(claim.size, 0);
    });
  });

  describe("releaseClaims()", () => {
    it("removes every claim", () => {
      SubscriptionReceiptRegistry.claim();
      SubscriptionReceiptRegistry.claim();

      SubscriptionReceiptRegistry.releaseClaims();

      assert.equal(SubscriptionReceiptRegistry.claims.size, 0);
    });
  });

  describe("merge()", () => {
    it("adds entries from adds list", () => {
      const adds = Type.list([receipt(Type.atom("room_a"), "page", "token-a")]);

      SubscriptionReceiptRegistry.merge(adds, Type.list());

      const stored = SubscriptionReceiptRegistry.entries.get(
        encodedSubscriptionReceiptKey(Type.atom("room_a"), "page"),
      );

      assert.equal(Bitstring.toText(Type.tupleGet(stored, 2)), "token-a");
    });

    it("removes entries listed in drops", () => {
      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "token-a")]),
        Type.list(),
      );

      SubscriptionReceiptRegistry.merge(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.isFalse(
        SubscriptionReceiptRegistry.entries.has(
          encodedSubscriptionReceiptKey(Type.atom("room_a"), "page"),
        ),
      );
    });

    it("leaves entries not mentioned in adds or drops in place", () => {
      SubscriptionReceiptRegistry.merge(
        Type.list([
          receipt(Type.atom("room_a"), "page", "token-a"),
          receipt(Type.atom("room_b"), "comp_1", "token-b"),
        ]),
        Type.list(),
      );

      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_c"), "page", "token-c")]),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      const surviving = SubscriptionReceiptRegistry.entries.get(
        encodedSubscriptionReceiptKey(Type.atom("room_b"), "comp_1"),
      );

      assert.equal(Bitstring.toText(Type.tupleGet(surviving, 2)), "token-b");
    });

    it("overwrites an existing entry when the same key is added again", () => {
      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "old-token")]),
        Type.list(),
      );

      SubscriptionReceiptRegistry.merge(
        Type.list([receipt(Type.atom("room_a"), "page", "new-token")]),
        Type.list(),
      );

      const stored = SubscriptionReceiptRegistry.entries.get(
        encodedSubscriptionReceiptKey(Type.atom("room_a"), "page"),
      );

      assert.equal(Bitstring.toText(Type.tupleGet(stored, 2)), "new-token");
    });

    it("is a no-op when dropping a key that is not present", () => {
      SubscriptionReceiptRegistry.merge(
        Type.list(),
        Type.list([key(Type.atom("room_a"), "page")]),
      );

      assert.equal(SubscriptionReceiptRegistry.entries.size, 0);
    });
  });

  describe("populate()", () => {
    it("replaces existing entries with the passed iterable", () => {
      const oldReceipt = receipt(Type.atom("room_a"), "page", "token-a");
      const newReceipt = receipt(Type.atom("room_b"), "comp_1", "token-b");
      const newKey = Type.encodeMapKey(key(Type.atom("room_b"), "comp_1"));

      SubscriptionReceiptRegistry.populate([["old-key", oldReceipt]]);
      SubscriptionReceiptRegistry.populate([[newKey, newReceipt]]);

      assert.equal(SubscriptionReceiptRegistry.entries.size, 1);
      assert.equal(SubscriptionReceiptRegistry.entries.get(newKey), newReceipt);
    });

    it("keys each entry by its own channel and cid, whatever key it came with", () => {
      const triple = receipt(Type.atom("room_a"), "page", "token-a");
      const currentKey = Type.encodeMapKey(key(Type.atom("room_a"), "page"));

      SubscriptionReceiptRegistry.populate([["stale-key", triple]]);

      assert.equal(SubscriptionReceiptRegistry.entries.get(currentKey), triple);
      assert.isFalse(SubscriptionReceiptRegistry.entries.has("stale-key"));
    });
  });
});
