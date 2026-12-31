"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  registerWebApis,
  setDataLayer,
  sinon,
} from "./support/helpers.mjs";

import BrowserLocation from "../../assets/js/browser_location.mjs";
import Client from "../../assets/js/client.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import IdentityBroadcast from "../../assets/js/identity_broadcast.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import LocalDatabase from "../../assets/js/local_database.mjs";
import PageUser from "../../assets/js/page_user.mjs";
import Sse from "../../assets/js/sse.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("PageUser", () => {
  let originalActorKeyChanges, originalDataLayer;

  // No page has the epoch -1, and noting its start clears the change of user a mount in another
  // test file can have left behind.
  beforeEach(() => {
    originalActorKeyChanges = LocalDatabase.actorKeyChanges;
    originalDataLayer = Hologram.dataLayer;

    setDataLayer();
    LocalDatabase.actorKeyChanges = 2;

    PageUser.noteMountEpochStart(-1);
  });

  afterEach(() => {
    PageUser.noteMountEpochStart(-1);

    LocalDatabase.actorKeyChanges = originalActorKeyChanges;
    Hologram.dataLayer = originalDataLayer;
  });

  // Mounts the page of the epoch, whose mount data moves the count to the given one.
  const mountTakingUpUser = (epoch, changesAfter) => {
    const changesBefore = PageUser.changesBeforeMount(epoch);
    LocalDatabase.actorKeyChanges = changesAfter;
    PageUser.noteMount(epoch, changesBefore);
  };

  describe("actorKeyChanges()", () => {
    it("is 0 when the app has no data layer", () => {
      Hologram.dataLayer = null;

      assert.equal(PageUser.actorKeyChanges(), 0);
    });

    it("is the data layer's count when the app has one", () => {
      assert.equal(PageUser.actorKeyChanges(), 2);
    });
  });

  describe("changesBeforeMount()", () => {
    beforeEach(() => {
      PageUser.noteMountEpochStart(5);
      LocalDatabase.actorKeyChanges = 3;
    });

    it("is the count noted when the epoch began", () => {
      assert.equal(PageUser.changesBeforeMount(5), 2);
    });

    it("is the count now for an epoch whose start wasn't noted", () => {
      assert.equal(PageUser.changesBeforeMount(6), 3);
    });
  });

  describe("checkIdentity()", () => {
    let confirmStub, fetchIdentityTagStub, reloadStub;

    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
      confirmStub = sinon.stub(IdentityBroadcast, "confirm");
      fetchIdentityTagStub = sinon.stub(Client, "fetchIdentityTag");
      reloadStub = sinon.stub(BrowserLocation, "reload");
    });

    afterEach(() => {
      reloadStub.restore();
      fetchIdentityTagStub.restore();
      confirmStub.restore();
      clearIdentityTracker();
    });

    // A logout in a document loaded after this one, for one.
    it("loads the page afresh when the identity changed", async () => {
      fetchIdentityTagStub.resolves("2.tag-2");

      await PageUser.checkIdentity();

      sinon.assert.calledOnce(reloadStub);
      assert.equal(IdentityTracker.tag, "2.tag-2");
    });

    // A click or a queued command can come back while the check waits for its answer, and see the
    // change first.
    it("loads the page afresh when another response saw the change first", async () => {
      fetchIdentityTagStub.callsFake(async () => {
        IdentityTracker.observe("2.tag-2");
        return "2.tag-2";
      });

      await PageUser.checkIdentity();

      sinon.assert.calledOnce(reloadStub);
    });

    it("leaves the page as it is when the identity is the same", async () => {
      fetchIdentityTagStub.resolves("1.tag-1");

      await PageUser.checkIdentity();

      sinon.assert.notCalled(reloadStub);
    });

    it("has the other tabs told of the tag the answer named", async () => {
      fetchIdentityTagStub.resolves("1.tag-1");

      await PageUser.checkIdentity();

      sinon.assert.calledOnceWithExactly(confirmStub, "1.tag-1", {
        moved: false,
      });
    });

    it("says so when the answer moved the tracker, which posted the tag", async () => {
      fetchIdentityTagStub.resolves("2.tag-2");

      await PageUser.checkIdentity();

      sinon.assert.calledOnceWithExactly(confirmStub, "2.tag-2", {
        moved: true,
      });
    });

    it("tells the other tabs of the tag when another response moved the tracker to it first", async () => {
      fetchIdentityTagStub.callsFake(async () => {
        IdentityTracker.observe("2.tag-2");
        return "2.tag-2";
      });

      await PageUser.checkIdentity();

      sinon.assert.calledOnceWithExactly(confirmStub, "2.tag-2", {
        moved: false,
      });
    });

    // Offline, say.
    it("leaves the page as it is when no answer comes", async () => {
      fetchIdentityTagStub.resolves(null);

      await PageUser.checkIdentity();

      sinon.assert.notCalled(reloadStub);
    });
  });

  describe("initIdentity()", () => {
    let originalIdentityTag, originalUserSeal;

    beforeEach(() => {
      originalIdentityTag = globalThis.Hologram.identityTag;
      originalUserSeal = globalThis.Hologram.userSeal;
    });

    afterEach(() => {
      globalThis.Hologram.identityTag = originalIdentityTag;
      globalThis.Hologram.userSeal = originalUserSeal;
      IdentityTracker.init(null, null);
    });

    // Its commands carry the seal, which the server answers a refusal by the CSRF check by.
    it("starts the identity tracker on the boot data's identity and user seal", () => {
      globalThis.Hologram.identityTag = "1.tag-1";
      globalThis.Hologram.userSeal = "seal-1";

      PageUser.initIdentity();

      assert.equal(IdentityTracker.tag, "1.tag-1");
      assert.equal(IdentityTracker.sealOf(IdentityTracker.period), "seal-1");
    });
  });

  describe("isCurrent()", () => {
    it("is true when the user didn't change since the stamp", () => {
      assert.isTrue(PageUser.isCurrent(5, 2));
    });

    it("is true for a pushed action when the user didn't change since the stamp", () => {
      assert.isTrue(PageUser.isCurrent(5, 2, true));
    });

    it("is true whoever is logged in for an action with a null stamp", () => {
      LocalDatabase.actorKeyChanges = 3;

      assert.isTrue(PageUser.isCurrent(5, null, true));
    });

    it("is false when the user changed since the stamp and no mount made the change", () => {
      LocalDatabase.actorKeyChanges = 3;

      assert.isFalse(PageUser.isCurrent(5, 2));
    });

    it("is false when the user changed before a mount that made no change", () => {
      LocalDatabase.actorKeyChanges = 3;
      mountTakingUpUser(5, 3);

      assert.isFalse(PageUser.isCurrent(5, 2));
    });

    describe("after a mount that took up another user", () => {
      // The count moves twice between the start of the page's epoch and the end of the mount.
      beforeEach(() => {
        PageUser.noteMountEpochStart(5);
        mountTakingUpUser(5, 4);
      });

      it("is true for a stamp from the start of the page's epoch", () => {
        assert.isTrue(PageUser.isCurrent(5, 2));
      });

      it("is true for a stamp from between the changes", () => {
        assert.isTrue(PageUser.isCurrent(5, 3));
      });

      it("is false for a pushed action", () => {
        assert.isFalse(PageUser.isCurrent(5, 2, true));
      });

      it("is false for another page's epoch", () => {
        assert.isFalse(PageUser.isCurrent(4, 2));
      });

      it("is false for a stamp from before the page's epoch began", () => {
        assert.isFalse(PageUser.isCurrent(5, 1));
      });

      it("is false when the user changed again after the mount", () => {
        LocalDatabase.actorKeyChanges = 5;

        assert.isFalse(PageUser.isCurrent(5, 2));
      });
    });
  });

  describe("isOfEndedIdentity()", () => {
    beforeEach(() => {
      IdentityTracker.init("1.tag-1");
    });

    afterEach(() => {
      clearIdentityTracker();
    });

    it("is true for a payload of a period that has ended", () => {
      const identityPeriod = IdentityTracker.period;
      IdentityTracker.observe("2.tag-2");

      assert.isTrue(PageUser.isOfEndedIdentity({identityPeriod}));
    });

    it("is false for a payload of the current period", () => {
      const identityPeriod = IdentityTracker.period;

      assert.isFalse(PageUser.isOfEndedIdentity({identityPeriod}));
    });

    it("is false for a payload with a null period", () => {
      assert.isFalse(PageUser.isOfEndedIdentity({identityPeriod: null}));
    });

    it("is false for a payload with no period", () => {
      assert.isFalse(PageUser.isOfEndedIdentity({}));
    });
  });

  describe("originOf()", () => {
    it("is the page of the epoch with the user of now", () => {
      assert.deepStrictEqual(PageUser.originOf(5), {
        epoch: 5,
        actorKeyChanges: 2,
      });
    });
  });

  describe("noteMountEpochStart()", () => {
    it("ends what the last mount's change of user kept", () => {
      PageUser.noteMountEpochStart(5);
      mountTakingUpUser(5, 3);
      assert.isTrue(PageUser.isCurrent(5, 2));

      PageUser.noteMountEpochStart(6);

      assert.isFalse(PageUser.isCurrent(5, 2));
    });
  });

  describe("takePeriod()", () => {
    let originalIdentityPeriod, originalPageUserSeal, originalReceiptsPeriod;

    beforeEach(() => {
      originalIdentityPeriod = PageUser.identityPeriod;
      originalPageUserSeal = globalThis.Hologram.pageUserSeal;
      originalReceiptsPeriod = Sse.receiptsPeriod;

      PageUser.identityPeriod = "period-left";
      globalThis.Hologram.pageUserSeal = "seal-left";
      Sse.receiptsPeriod = "period-left";

      IdentityTracker.init("1.tag-1", "seal-1");
    });

    afterEach(() => {
      // Drops the seal too, which clearIdentityTracker leaves.
      IdentityTracker.init(null, null);
      clearIdentityTracker();

      PageUser.identityPeriod = originalIdentityPeriod;
      globalThis.Hologram.pageUserSeal = originalPageUserSeal;
      Sse.receiptsPeriod = originalReceiptsPeriod;
    });

    it("sets the page's period, its user's seal and its receipts' period", () => {
      PageUser.takePeriod(IdentityTracker.period);

      assert.equal(PageUser.identityPeriod, IdentityTracker.period);
      assert.equal(globalThis.Hologram.pageUserSeal, "seal-1");
      assert.equal(Sse.receiptsPeriod, IdentityTracker.period);
    });

    it("leaves the receipts' period alone for a page with no period", () => {
      PageUser.takePeriod(null);

      assert.isNull(PageUser.identityPeriod);
      assert.isNull(globalThis.Hologram.pageUserSeal);
      assert.equal(Sse.receiptsPeriod, "period-left");
    });
  });
});
