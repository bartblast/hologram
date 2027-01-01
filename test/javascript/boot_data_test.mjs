/* eslint-disable hologram/no-term-field-access -- boot data and script elements, not terms */

"use strict";

import {
  assert,
  defineRuntimeGlobals,
  registerWebApis,
  sinon,
} from "./support/helpers.mjs";

import App from "../../assets/js/app.mjs";
import BootData from "../../assets/js/boot_data.mjs";
import Hologram from "../../assets/js/hologram.mjs";
import HologramRuntimeError from "../../assets/js/errors/runtime_error.mjs";
import IdentityTracker from "../../assets/js/identity_tracker.mjs";
import MountData from "../../assets/js/mount_data.mjs";

defineRuntimeGlobals();
registerWebApis();

describe("BootData", () => {
  const fieldNames = [
    "assetManifest",
    "buildDigest",
    "chunksDigest",
    "csrfToken",
    "identityTag",
    "initialChunkDigests",
    "initialPageDigest",
    "instanceId",
    "instanceToken",
    "replicaId",
    "replicaToken",
    "userSeal",
  ];

  let originalDataLayer, originalFields, originalHeld;

  const bootDataJson = (instanceId) =>
    JSON.stringify({
      assetManifest: {"hologram/runtime.js": "/hologram/runtime-AAAA.js"},
      buildDigest: "my_build_digest",
      chunks: ["CCCCCCCC"],
      chunksDigest: "my_chunks_digest",
      csrfToken: "my_csrf_token",
      identityTag: "my_identity_tag",
      instanceId: instanceId,
      instanceToken: `${instanceId}-token`,
      pageDigest: "my_page_digest",
      userSeal: "my_user_seal",
    });

  const appendBlock = (instanceId, nonce = null, extraAttrs = {}) => {
    const block = document.createElement("script");
    block.type = "application/json";
    block.id = "hologram-boot-data";

    if (nonce !== null) {
      block.nonce = nonce;
    }

    for (const [name, value] of Object.entries(extraAttrs)) {
      block.setAttribute(name, value);
    }

    block.textContent = bootDataJson(instanceId);
    document.body.appendChild(block);

    return block;
  };

  beforeEach(() => {
    originalDataLayer = Hologram.dataLayer;
    originalHeld = MountData.held;

    originalFields = Object.fromEntries(
      fieldNames.map((name) => [name, globalThis.Hologram[name]]),
    );
  });

  afterEach(() => {
    document
      .querySelectorAll("#hologram-boot-data")
      .forEach((block) => block.remove());

    // With no block left, a read holds no boot data, so none leaks into a later test.
    BootData.read();

    for (const name of fieldNames) {
      globalThis.Hologram[name] = originalFields[name];
    }

    App.cspNonce = null;
    Hologram.dataLayer = originalDataLayer;
    MountData.held = originalHeld;
  });

  describe("ingest()", () => {
    // The data layer's fields, which are plain JSON and are passed on as they are.
    const dataLayerFields = {
      actorEntityId: "my_actor_entity_id",
      actorKey: "my_actor_key",
      syncAnswers: {eager: ["id"]},
      syncApplied: {replicaId: "my_replica_id", seq: 5},
      syncCountTypes: {count: "integer"},
      syncCounts: {count: 3},
      syncInverses: {"MyApp.Tag": {posts: ["MyApp.Post", "tags"]}},
      syncLazyKeys: {lazy: ["key"]},
      syncLogSeq: "my_sync_log_seq",
      syncPoint: "my_sync_point",
      syncPolicyDigest: "my_sync_policy_digest",
      syncRebuildSeq: 4,
      syncRows: {rows: []},
      syncTokensDigest: "my_sync_tokens_digest",
    };

    it("hands the data layer its fields and drops the held mount data", () => {
      const ingestMountData = sinon.spy();

      BootData.data = {...dataLayerFields, pageDigest: "my_page_digest"};
      Hologram.dataLayer = {ingestMountData};
      MountData.held = {pageDigest: "held"};

      BootData.ingest();

      sinon.assert.calledOnceWithExactly(ingestMountData, {
        ...dataLayerFields,
        identityPeriod: IdentityTracker.documentPeriod,
      });

      assert.isNull(MountData.held);
    });

    it("drops the held mount data in an app without a data layer", () => {
      BootData.data = dataLayerFields;
      Hologram.dataLayer = null;
      MountData.held = {pageDigest: "held"};

      BootData.ingest();

      assert.isNull(MountData.held);
    });
  });

  describe("isIngestPending()", () => {
    it("is true until the data layer has read its store", () => {
      BootData.data = {};
      Hologram.dataLayer = {isStoreRestored: false};

      assert.isTrue(BootData.isIngestPending());
    });

    it("is false once the data layer has read its store", () => {
      BootData.data = {};
      Hologram.dataLayer = {isStoreRestored: true};

      assert.isFalse(BootData.isIngestPending());
    });

    it("is false in a document with no boot data", () => {
      BootData.data = null;
      Hologram.dataLayer = {isStoreRestored: false};

      assert.isFalse(BootData.isIngestPending());
    });

    it("is false in an app without a data layer", () => {
      BootData.data = {};
      Hologram.dataLayer = null;

      assert.isFalse(BootData.isIngestPending());
    });
  });

  describe("read()", () => {
    it("puts the block's plain fields where the runtime reads them", () => {
      App.cspNonce = "my_nonce";
      appendBlock("my_instance_id", "my_nonce");

      BootData.read();

      assert.deepStrictEqual(globalThis.Hologram.assetManifest, {
        "hologram/runtime.js": "/hologram/runtime-AAAA.js",
      });

      assert.equal(globalThis.Hologram.buildDigest, "my_build_digest");
      assert.equal(globalThis.Hologram.chunksDigest, "my_chunks_digest");
      assert.equal(globalThis.Hologram.csrfToken, "my_csrf_token");
      assert.equal(globalThis.Hologram.identityTag, "my_identity_tag");

      assert.deepStrictEqual(globalThis.Hologram.initialChunkDigests, [
        "CCCCCCCC",
      ]);

      assert.equal(globalThis.Hologram.initialPageDigest, "my_page_digest");
      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");

      assert.equal(globalThis.Hologram.instanceToken, "my_instance_id-token");
      assert.equal(globalThis.Hologram.userSeal, "my_user_seal");
    });

    it("passes over a block without the document's nonce in favor of the one with it", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "other_nonce");
      appendBlock("my_instance_id", "my_nonce");

      BootData.read();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("passes over a block whose attributes hold an absorbed script tag", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "my_nonce", {
        "data-x": '<script id="a"',
      });
      appendBlock("my_instance_id", "my_nonce");

      BootData.read();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("passes over a block whose attributes hold an absorbed style tag, whatever its case", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "my_nonce", {"data-x": "<STYLE>"});
      appendBlock("my_instance_id", "my_nonce");

      BootData.read();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("throws when no block carries the document's nonce", () => {
      App.cspNonce = "my_nonce";
      appendBlock("forged_instance_id", "other_nonce");

      assert.throws(
        () => BootData.read(),
        HologramRuntimeError,
        "The page's boot data could not be read: no boot data block carries the document's nonce",
      );
    });

    it("takes the one block there is in a document without a nonce", () => {
      appendBlock("my_instance_id");

      BootData.read();

      assert.equal(globalThis.Hologram.instanceId, "my_instance_id");
    });

    it("sets nothing in a document with no block", () => {
      globalThis.Hologram.instanceId = "untouched";

      BootData.read();

      assert.equal(globalThis.Hologram.instanceId, "untouched");
    });
  });

  describe("removeBlock()", () => {
    it("takes out only the block that was read", () => {
      App.cspNonce = "my_nonce";
      const otherBlock = appendBlock("other_instance_id", "other_nonce");
      const block = appendBlock("my_instance_id", "my_nonce");

      BootData.read();
      BootData.removeBlock();

      assert.isFalse(block.isConnected);
      assert.isTrue(otherBlock.isConnected);
    });

    it("does nothing the second time", () => {
      const block = appendBlock("my_instance_id");

      BootData.read();
      BootData.removeBlock();

      // Put back, so that a second removal would show.
      document.body.appendChild(block);
      BootData.removeBlock();

      assert.isTrue(block.isConnected);
    });

    it("does nothing when no block was read", () => {
      BootData.read();

      const block = appendBlock("my_instance_id");
      BootData.removeBlock();

      assert.isTrue(block.isConnected);
    });
  });
});
