"use strict";

import {assert} from "./support/helpers.mjs";

import DropDigest from "../../assets/js/drop_digest.mjs";

// The same vectors Hologram.Sync.FrameTest checks drop_digest/2 against: the server hashes the ids
// a client is told to drop, and the client finds them only if both sides agree on every bit.
describe("DropDigest", () => {
  describe("digest()", () => {
    it("hashes a salt and an id the way the server does", () => {
      assert.equal(
        DropDigest.digest("salt", "02y1zRviSAYGVwSyzxs4q7"),
        "cb73f507346fd15a",
      );
    });

    it("hashes nothing at all as SHA-256 does", () => {
      assert.equal(DropDigest.digest("", ""), "e3b0c44298fc1c14");
    });

    it("hashes a short message as SHA-256 does", () => {
      assert.equal(DropDigest.digest("a", "b"), "fb8e20fc2e4c3f24");
    });

    it("hashes a message longer than one block", () => {
      assert.equal(
        DropDigest.digest("x".repeat(40), "y".repeat(40)),
        "5f23e845240fffa4",
      );
    });

    it("hashes the same id differently under another salt", () => {
      const id = "02y1zRviSAYGVwSyzxs4q7";

      assert.notEqual(
        DropDigest.digest("salt", id),
        DropDigest.digest("other", id),
      );
    });
  });
});
