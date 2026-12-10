"use strict";

import {assert, defineRuntimeGlobals, UUID_REGEX} from "./support/helpers.mjs";

import IdentityTracker from "../../assets/js/identity_tracker.mjs";

defineRuntimeGlobals();

describe("IdentityTracker", () => {
  beforeEach(() => IdentityTracker.init("1.tag-1"));

  afterEach(() => {
    IdentityTracker.documentPeriod = null;
    IdentityTracker.onChange = null;
    IdentityTracker.period = null;
    IdentityTracker.periods = new Set();
    IdentityTracker.tag = null;
  });

  describe("init()", () => {
    it("starts a period for the identity the document was rendered for", () => {
      assert.equal(IdentityTracker.tag, "1.tag-1");
      assert.match(IdentityTracker.period, UUID_REGEX);
      assert.equal(IdentityTracker.documentPeriod, IdentityTracker.period);
    });

    it("knows no identity when the document names none", () => {
      IdentityTracker.init(undefined);

      assert.isNull(IdentityTracker.tag);
      assert.match(IdentityTracker.period, UUID_REGEX);
    });
  });

  describe("isCurrent()", () => {
    it("is true for the period that lasts now", () => {
      assert.isTrue(IdentityTracker.isCurrent(IdentityTracker.period));
    });

    it("is false for a period that has ended", () => {
      const endedPeriod = IdentityTracker.period;
      IdentityTracker.observe("2.tag-2");

      assert.isFalse(IdentityTracker.isCurrent(endedPeriod));
    });

    // Before any period has started, no period is the current one either.
    it("is false for no period", () => {
      IdentityTracker.period = null;

      assert.isFalse(IdentityTracker.isCurrent(null));
      assert.isFalse(IdentityTracker.isCurrent(undefined));
    });
  });

  describe("isOwnPeriod()", () => {
    it("is true for the period the document started in", () => {
      assert.isTrue(
        IdentityTracker.isOwnPeriod(IdentityTracker.documentPeriod),
      );
    });

    it("is true for a later period, lasting or ended", () => {
      const secondPeriod = IdentityTracker.observe("2.tag-2");
      const thirdPeriod = IdentityTracker.observe("3.tag-3");

      assert.isTrue(IdentityTracker.isOwnPeriod(secondPeriod));
      assert.isTrue(IdentityTracker.isOwnPeriod(thirdPeriod));
    });

    // A period another document started, named by a snapshot that document took.
    it("is false for a period this document never started", () => {
      assert.isFalse(IdentityTracker.isOwnPeriod("period-of-another-document"));
    });

    it("is false for no period", () => {
      assert.isFalse(IdentityTracker.isOwnPeriod(null));
      assert.isFalse(IdentityTracker.isOwnPeriod(undefined));
    });
  });

  describe("isCurrentTag()", () => {
    it("is true for the tag of the latest response", () => {
      assert.isTrue(IdentityTracker.isCurrentTag("1.tag-1"));
    });

    it("is false for another tag", () => {
      assert.isFalse(IdentityTracker.isCurrentTag("2.tag-2"));
    });

    it("is false for no tag, even when no tag is known", () => {
      IdentityTracker.init(undefined);

      assert.isFalse(IdentityTracker.isCurrentTag(null));
      assert.isFalse(IdentityTracker.isCurrentTag(undefined));
    });
  });

  describe("observe()", () => {
    describe("onChange", () => {
      let changes;

      beforeEach(() => {
        changes = [];
        IdentityTracker.onChange = (tag) => changes.push(tag);
      });

      it("is called with the new tag when the tag changes", () => {
        IdentityTracker.observe("2.tag-2");

        assert.deepStrictEqual(changes, ["2.tag-2"]);
      });

      it("is not called for the tag the tracker holds", () => {
        IdentityTracker.observe("1.tag-1");

        assert.deepStrictEqual(changes, []);
      });

      it("is not called for no tag", () => {
        IdentityTracker.observe(null);
        IdentityTracker.observe(undefined);

        assert.deepStrictEqual(changes, []);
      });

      it("is not called by init()", () => {
        IdentityTracker.init("2.tag-2");

        assert.deepStrictEqual(changes, []);
      });
    });

    it("keeps the period while the tag stays the same", () => {
      const period = IdentityTracker.period;

      assert.equal(IdentityTracker.observe("1.tag-1"), period);
      assert.equal(IdentityTracker.period, period);
    });

    it("starts a new period when the tag changes", () => {
      const period = IdentityTracker.period;

      const newPeriod = IdentityTracker.observe("2.tag-2");

      assert.notEqual(newPeriod, period);
      assert.match(newPeriod, UUID_REGEX);
      assert.equal(IdentityTracker.period, newPeriod);
      assert.equal(IdentityTracker.tag, "2.tag-2");
      assert.equal(IdentityTracker.documentPeriod, period);
    });

    // A logout and a login back as the same user give the same tag, and what the identity in
    // between put in the client's state must not count as the first one's.
    it("starts a new period when the tag changes back", () => {
      const firstPeriod = IdentityTracker.period;
      const secondPeriod = IdentityTracker.observe("2.tag-2");
      const thirdPeriod = IdentityTracker.observe("1.tag-1");

      assert.notEqual(thirdPeriod, firstPeriod);
      assert.notEqual(thirdPeriod, secondPeriod);
    });

    it("keeps the period when the response carries no tag", () => {
      const period = IdentityTracker.period;

      assert.equal(IdentityTracker.observe(null), period);
      assert.equal(IdentityTracker.observe(undefined), period);
      assert.equal(IdentityTracker.tag, "1.tag-1");
    });
  });

  describe("observeResponse()", () => {
    it("reads the tag from the response's header", () => {
      const response = {
        headers: new Headers({"hologram-identity-tag": "2.tag-2"}),
      };

      const period = IdentityTracker.observeResponse(response);

      assert.equal(IdentityTracker.tag, "2.tag-2");
      assert.equal(period, IdentityTracker.period);
    });

    it("keeps the period when the response has no tag header", () => {
      const period = IdentityTracker.period;

      assert.equal(
        IdentityTracker.observeResponse({headers: new Headers()}),
        period,
      );
    });
  });

  describe("isBehind()", () => {
    beforeEach(() => {
      IdentityTracker.init("5.tag");
    });

    it("is true for another identity with an older stamp", () => {
      assert.isTrue(IdentityTracker.isBehind("4.other"));
    });

    // Neither of two changes made at one moment can be taken for the later one.
    it("is true for another identity with the same stamp", () => {
      assert.isTrue(IdentityTracker.isBehind("5.other"));
    });

    it("is false for a newer stamp", () => {
      assert.isFalse(IdentityTracker.isBehind("6.other"));
    });

    it("is false for the current tag", () => {
      assert.isFalse(IdentityTracker.isBehind("5.tag"));
    });

    it("is false for no tag", () => {
      assert.isFalse(IdentityTracker.isBehind(null));
      assert.isFalse(IdentityTracker.isBehind(undefined));
    });

    it("is false while no tag is known", () => {
      IdentityTracker.init(null);

      assert.isFalse(IdentityTracker.isBehind("1.tag"));
    });

    it("compares stamps as numbers", () => {
      IdentityTracker.init("9.tag");

      assert.isFalse(IdentityTracker.isBehind("10.other"));
    });
  });

  describe("isOlder()", () => {
    beforeEach(() => {
      IdentityTracker.init("5.tag");
    });

    it("is true for another identity with an older stamp", () => {
      assert.isTrue(IdentityTracker.isOlder("4.other"));
    });

    it("is false for another identity with the same stamp", () => {
      assert.isFalse(IdentityTracker.isOlder("5.other"));
    });

    it("is false for a newer stamp", () => {
      assert.isFalse(IdentityTracker.isOlder("6.other"));
    });

    // A cookie that was cleared isn't a cookie that hasn't caught up.
    it("is false for the tag of a request with no session", () => {
      assert.isFalse(IdentityTracker.isOlder("none.other"));
    });
  });

  describe("observeResponse()", () => {
    const responseWith = (tag) => ({
      headers: new Headers(tag === null ? {} : {"hologram-identity-tag": tag}),
    });

    beforeEach(() => {
      IdentityTracker.init("5.tag");
    });

    it("takes in a newer tag", () => {
      const period = IdentityTracker.observeResponse(responseWith("6.other"));

      assert.equal(IdentityTracker.tag, "6.other");
      assert.equal(period, IdentityTracker.period);
    });

    it("answers the current period for the current tag", () => {
      const period = IdentityTracker.period;

      assert.equal(
        IdentityTracker.observeResponse(responseWith("5.tag")),
        period,
      );
    });

    it("answers the current period for a response naming no tag", () => {
      const period = IdentityTracker.period;

      assert.equal(IdentityTracker.observeResponse(responseWith(null)), period);
    });

    for (const [name, tag] of [
      ["an older", "4.other"],
      ["a tied", "5.other"],
    ]) {
      it(`leaves the identity alone for ${name} tag`, () => {
        const period = IdentityTracker.period;

        IdentityTracker.observeResponse(responseWith(tag));

        assert.equal(IdentityTracker.tag, "5.tag");
        assert.equal(IdentityTracker.period, period);
      });

      it(`answers no period of this document for ${name} tag`, () => {
        const period = IdentityTracker.observeResponse(responseWith(tag));

        assert.equal(period, IdentityTracker.SUPERSEDED);
        assert.isFalse(IdentityTracker.isCurrent(period));
        assert.isFalse(IdentityTracker.isOwnPeriod(period));
      });
    }
  });

  describe("sealOf()", () => {
    const responseWith = (headers) => ({headers: new Headers(headers)});

    it("is the seal the document was rendered with for the document's period", () => {
      IdentityTracker.init("1.tag-1", "seal-1");

      assert.equal(
        IdentityTracker.sealOf(IdentityTracker.documentPeriod),
        "seal-1",
      );
    });

    it("is null for the document's period when the document names no seal", () => {
      assert.isNull(IdentityTracker.sealOf(IdentityTracker.documentPeriod));
    });

    // A document starts over with no seal of an earlier one.
    it("forgets the seals recorded before init()", () => {
      const period = IdentityTracker.observeResponse(
        responseWith({
          "hologram-identity-tag": "2.tag-2",
          "hologram-user-seal": "seal-2",
        }),
      );

      IdentityTracker.init("1.tag-1");

      assert.isNull(IdentityTracker.sealOf(period));
    });

    it("is the seal of a response for the period the response began", () => {
      const period = IdentityTracker.observeResponse(
        responseWith({
          "hologram-identity-tag": "2.tag-2",
          "hologram-user-seal": "seal-2",
        }),
      );

      assert.equal(IdentityTracker.sealOf(period), "seal-2");
    });

    // The period lasts while the tag stays the same, so its seals all name one user.
    it("is the latest seal of a response for the period the response went on", () => {
      IdentityTracker.init("1.tag-1", "seal-1");

      const period = IdentityTracker.observeResponse(
        responseWith({
          "hologram-identity-tag": "1.tag-1",
          "hologram-user-seal": "seal-1-again",
        }),
      );

      assert.equal(period, IdentityTracker.documentPeriod);
      assert.equal(IdentityTracker.sealOf(period), "seal-1-again");
    });

    it("keeps the period's seal for a response with no seal", () => {
      IdentityTracker.init("1.tag-1", "seal-1");

      const period = IdentityTracker.observeResponse(
        responseWith({"hologram-identity-tag": "1.tag-1"}),
      );

      assert.equal(IdentityTracker.sealOf(period), "seal-1");
    });

    it("records no seal of a response that is superseded", () => {
      IdentityTracker.init("5.tag", "seal-5");

      const period = IdentityTracker.observeResponse(
        responseWith({
          "hologram-identity-tag": "4.other",
          "hologram-user-seal": "seal-4",
        }),
      );

      assert.equal(period, IdentityTracker.SUPERSEDED);
      assert.isNull(IdentityTracker.sealOf(IdentityTracker.SUPERSEDED));
      assert.equal(IdentityTracker.sealOf(IdentityTracker.period), "seal-5");
    });

    // Another tab's broadcast, or the server's answer to who is signed in.
    it("is null for a period begun by a tag alone", () => {
      const period = IdentityTracker.observe("2.tag-2");

      assert.isNull(IdentityTracker.sealOf(period));
    });

    it("is null for no period", () => {
      assert.isNull(IdentityTracker.sealOf(null));
      assert.isNull(IdentityTracker.sealOf(undefined));
    });
  });

  describe("takeResponse()", () => {
    beforeEach(() => {
      IdentityTracker.init("5.tag", "seal-1");
    });

    for (const [name, tag] of [
      ["an older", "4.other"],
      ["a tied", "5.other"],
      ["a newer", "6.other"],
    ]) {
      it(`takes in ${name} tag and starts a period with the response's seal`, () => {
        const documentPeriod = IdentityTracker.period;

        const period = IdentityTracker.takeResponse({
          headers: new Headers({
            "hologram-identity-tag": tag,
            "hologram-user-seal": "seal-2",
          }),
        });

        assert.equal(IdentityTracker.tag, tag);
        assert.equal(period, IdentityTracker.period);
        assert.notEqual(period, documentPeriod);
        assert.equal(IdentityTracker.sealOf(period), "seal-2");
      });
    }

    it("answers the current period for a response naming no tag", () => {
      const period = IdentityTracker.period;

      assert.equal(
        IdentityTracker.takeResponse({headers: new Headers()}),
        period,
      );

      assert.equal(IdentityTracker.tag, "5.tag");
    });
  });

  describe("tagFor()", () => {
    it("is the tag of the identity while the period lasts", () => {
      assert.equal(IdentityTracker.tagFor(IdentityTracker.period), "1.tag-1");
    });

    // The state can hold what two identities put in it.
    it("is null once the period has ended", () => {
      const endedPeriod = IdentityTracker.period;
      IdentityTracker.observe("2.tag-2");

      assert.isNull(IdentityTracker.tagFor(endedPeriod));
    });
  });
});
