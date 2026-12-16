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

  beforeEach(() => {
    SubscriptionReceiptRegistry.entries.clear();
    SubscriptionReceiptRegistry.releaseClaims();
  });

  afterEach(() => {
    SubscriptionReceiptRegistry.entries.clear();
    SubscriptionReceiptRegistry.releaseClaims();
  });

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
