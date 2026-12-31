"use strict";

import {
  assert,
  clearIdentityTracker,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import MountData from "../../assets/js/mount_data.mjs";
import Serializer from "../../assets/js/serializer.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("MountData", () => {
  const componentRegistry = Type.map([[Type.bitstring("page"), Type.map()]]);
  const pageModule = Type.alias("MyPage");
  const pageParams = Type.map([[Type.atom("id"), Type.integer(1)]]);
  const requestedPageModule = Type.alias("MyRequestedPage");
  const requestedPageParams = Type.map([[Type.atom("id"), Type.integer(2)]]);
  const selfEchoes = Type.list([Type.atom("echo")]);
  const subReceiptAdds = Type.list([Type.atom("add")]);
  const subReceiptDrops = Type.list([Type.atom("drop")]);

  const serialized = (term) => JSON.parse(Serializer.serialize(term));

  const serializedRequestedPage = {
    pageModule: serialized(requestedPageModule),
    pageParams: serialized(requestedPageParams),
  };

  // The fields a page without a data layer is sent with, the same in a payload and in boot data.
  const requiredFields = {
    componentRegistry: serialized(componentRegistry),
    pageDigest: "page-digest",
    pageModule: serialized(pageModule),
    pageParams: serialized(pageParams),
    selfEchoes: serialized(selfEchoes),
    subReceiptAdds: serialized(subReceiptAdds),
    subReceiptDrops: serialized(subReceiptDrops),
  };

  // The data layer's fields, which are plain JSON and are passed on as they are.
  const dataLayerFields = {
    actorEntityId: "actor-entity-id",
    actorKey: "actor-key",
    syncAnswers: {eager: ["id"]},
    syncApplied: {replicaId: "replica-id", seq: 5},
    syncCountTypes: {count: "integer"},
    syncCounts: {count: 3},
    syncInverses: {"MyApp.Tag": {posts: ["MyApp.Post", "tags"]}},
    syncLazyKeys: {lazy: ["key"]},
    syncLogSeq: "sync-log-seq",
    syncPoint: "sync-point",
    syncPolicyDigest: "sync-policy-digest",
    syncRebuildSeq: 4,
    syncRows: {rows: []},
    syncTokensDigest: "sync-tokens-digest",
  };

  const absentDataLayerFields = Object.fromEntries(
    Object.keys(dataLayerFields).map((name) => [name, undefined]),
  );

  const decodedFields = {
    componentRegistry,
    pageDigest: "page-digest",
    pageModule,
    pageParams,
    selfEchoes,
    subReceiptAdds,
    subReceiptDrops,
  };

  let originalHeld,
    originalIsExpected,
    originalScrollPosition,
    originalServerError;

  beforeEach(() => {
    originalHeld = MountData.held;
    originalIsExpected = MountData.isExpected;
    originalScrollPosition = MountData.scrollPosition;
    originalServerError = MountData.takeServerError();

    MountData.held = null;
    MountData.isExpected = true;
    MountData.scrollPosition = null;
  });

  afterEach(() => {
    MountData.held = originalHeld;
    MountData.isExpected = originalIsExpected;
    MountData.scrollPosition = originalScrollPosition;
    MountData.holdServerError(originalServerError);
  });

  describe("deserializeRequestedPage()", () => {
    it("is null when no page is given", () => {
      assert.isNull(MountData.deserializeRequestedPage(undefined));
    });

    it("decodes the page's module and params", () => {
      assert.deepStrictEqual(
        MountData.deserializeRequestedPage(serializedRequestedPage),
        {pageModule: requestedPageModule, pageParams: requestedPageParams},
      );
    });
  });

  it("drop()", () => {
    MountData.held = {pageDigest: "held"};

    MountData.drop();

    assert.isNull(MountData.held);
  });

  it("expectPage()", () => {
    const held = {pageDigest: "held"};

    MountData.held = held;
    MountData.isExpected = false;
    MountData.scrollPosition = [10, 20];

    MountData.expectPage();

    assert.isTrue(MountData.isExpected);
    assert.isNull(MountData.scrollPosition);
    assert.equal(MountData.held, held);
  });

  describe("fromBootData()", () => {
    beforeEach(() => {
      IdentityTracker.init("1.tag-1");

      // Moves the tab to another period than the document's.
      IdentityTracker.observe("2.tag-2");
    });

    afterEach(() => {
      clearIdentityTracker();
    });

    it("decodes the terms and passes on the data layer's fields", () => {
      const mountData = MountData.fromBootData({
        ...requiredFields,
        ...dataLayerFields,
        chunks: ["AAAAAAAA"],
        requestedPage: serializedRequestedPage,
      });

      assert.deepStrictEqual(mountData, {
        ...decodedFields,
        ...dataLayerFields,
        chunkDigests: ["AAAAAAAA"],
        identityPeriod: IdentityTracker.documentPeriod,
        isServedState: true,
        requestedPage: {
          pageModule: requestedPageModule,
          pageParams: requestedPageParams,
        },
      });
    });

    it("takes the document's period, not the current one", () => {
      const mountData = MountData.fromBootData(requiredFields);

      assert.equal(mountData.identityPeriod, IdentityTracker.documentPeriod);
      assert.notEqual(mountData.identityPeriod, IdentityTracker.period);
    });

    it("has no requested page, chunks or data layer values when the boot data has none", () => {
      assert.deepStrictEqual(MountData.fromBootData(requiredFields), {
        ...decodedFields,
        ...absentDataLayerFields,
        chunkDigests: [],
        identityPeriod: IdentityTracker.documentPeriod,
        isServedState: true,
        requestedPage: null,
      });
    });
  });

  describe("fromPayload()", () => {
    it("decodes the terms and passes on the plain fields", () => {
      const claimedSubReceipts = [["key", "receipt"]];

      const mountData = MountData.fromPayload(
        {
          ...requiredFields,
          ...dataLayerFields,
          chunks: ["AAAAAAAA"],
          claimedSubReceipts,
          identityPeriod: "period-1",
          isPrefetched: true,
          requestedPage: serializedRequestedPage,
        },
        pageModule,
      );

      assert.deepStrictEqual(mountData, {
        ...decodedFields,
        ...dataLayerFields,
        chunkDigests: ["AAAAAAAA"],
        claimedSubReceipts,
        identityPeriod: "period-1",
        isPrefetched: true,
        requestedPage: {
          pageModule: requestedPageModule,
          pageParams: requestedPageParams,
        },
      });
    });

    it("has the defaults when the payload has only the required fields", () => {
      assert.deepStrictEqual(
        MountData.fromPayload(requiredFields, pageModule),
        {
          ...decodedFields,
          ...absentDataLayerFields,
          chunkDigests: [],
          claimedSubReceipts: null,
          identityPeriod: null,
          isPrefetched: false,
          requestedPage: null,
        },
      );
    });

    it("reuses the given page module", () => {
      const mountData = MountData.fromPayload(requiredFields, pageModule);

      assert.equal(mountData.pageModule, pageModule);
    });
  });

  it("hold()", () => {
    const mountData = {pageDigest: "new"};
    MountData.held = {pageDigest: "old"};

    MountData.hold(mountData);

    assert.equal(MountData.held, mountData);
  });

  describe("holdBootData()", () => {
    it("holds the boot data's mount data and returns it when none is held", () => {
      const mountData = MountData.holdBootData(requiredFields);

      assert.isTrue(mountData.isServedState);
      assert.equal(mountData.pageDigest, "page-digest");
      assert.equal(MountData.held, mountData);
    });

    it("keeps and returns what is held", () => {
      const held = {pageDigest: "held"};
      MountData.held = held;

      assert.equal(MountData.holdBootData(requiredFields), held);
      assert.equal(MountData.held, held);
    });
  });

  it("holdRestored()", () => {
    MountData.held = {pageDigest: "held"};

    MountData.holdRestored([10, 20]);

    assert.isNull(MountData.held);
    assert.isFalse(MountData.isExpected);
    assert.deepStrictEqual(MountData.scrollPosition, [10, 20]);
  });

  describe("restoreScroll()", () => {
    let scrollToStub;

    beforeEach(() => {
      scrollToStub = sinon.stub(window, "scrollTo");
    });

    afterEach(() => {
      scrollToStub.restore();
    });

    it("scrolls to the position once", () => {
      MountData.scrollPosition = [10, 20];

      MountData.restoreScroll();
      MountData.restoreScroll();

      sinon.assert.calledOnceWithExactly(scrollToStub, 10, 20);
      assert.isNull(MountData.scrollPosition);
    });

    it("doesn't scroll without a position", () => {
      MountData.restoreScroll();

      sinon.assert.notCalled(scrollToStub);
    });
  });

  describe("take()", () => {
    it("returns what is held and lets go of it", () => {
      const held = {pageDigest: "held"};
      MountData.held = held;

      assert.equal(MountData.take(requiredFields), held);
      assert.isNull(MountData.held);
    });

    it("returns the boot data's mount data when none is held", () => {
      const mountData = MountData.take(requiredFields);

      assert.isTrue(mountData.isServedState);
      assert.equal(mountData.pageDigest, "page-digest");
      assert.isNull(MountData.held);
    });
  });

  it("takeRestored()", () => {
    MountData.holdRestored([10, 20]);

    MountData.takeRestored();

    assert.isTrue(MountData.isExpected);

    // The page is scrolled only in the frame of its first render.
    assert.deepStrictEqual(MountData.scrollPosition, [10, 20]);
  });

  describe("takeServerError()", () => {
    it("returns the held lines and lets go of them", () => {
      const serverError = [[{text: "my message", tone: "banner"}]];
      MountData.holdServerError(serverError);

      assert.equal(MountData.takeServerError(), serverError);
      assert.isNull(MountData.takeServerError());
    });

    it("is null when none is held", () => {
      assert.isNull(MountData.takeServerError());
    });
  });
});
