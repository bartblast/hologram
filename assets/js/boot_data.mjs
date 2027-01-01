/* eslint-disable hologram/no-term-field-access -- the class's own boot data and element attributes, not terms */

"use strict";

import App from "./app.mjs";
import Hologram from "./hologram.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import MountData from "./mount_data.mjs";

// The boot data block of the document: what the server tells the runtime about the document and
// the page in it.
export default class BootData {
  // The first page's boot data as parsed from the block the server wrote, held for the mount, which
  // reads its terms, and for a restore from a snapshot, which reads its data-layer fields. Null in a
  // document with no block.
  static data = null;

  // The boot data block the boot data was read from, held until the first render takes it out of
  // the page (see removeBlock). Null in a document with no block, and once it is removed.
  static #block = null;

  // The data layer's part of the mount data, for a document whose first mount restores a snapshot
  // and so reads no mount data. It belongs to the document rather than to the state: who the
  // document was rendered for, the rows its render read, what the inverse sets in them reverse, the
  // ids of the ones each query was answered with, which of this browser's batches they include, the
  // point it read them at with the digest of the sync tokens the point was worked out under, how far
  // the log went when it read them, the rules they were judged by, and the rebuild its node knew. A
  // new document's database starts with none of them, so without them the restored page would act as
  // nobody - its queries and checks answered for an anonymous session, its writes made by nobody, and
  // its stored rows cleared as somebody else's - and read none of the rows the server just sent.
  static ingest() {
    Hologram.dataLayer?.ingestMountData({
      actorEntityId: $.data.actorEntityId,
      actorKey: $.data.actorKey,
      identityPeriod: IdentityTracker.documentPeriod,
      syncAnswers: $.data.syncAnswers,
      syncApplied: $.data.syncApplied,
      syncCountTypes: $.data.syncCountTypes,
      syncCounts: $.data.syncCounts,
      syncInverses: $.data.syncInverses,
      syncLazyKeys: $.data.syncLazyKeys,
      syncLogSeq: $.data.syncLogSeq,
      syncPoint: $.data.syncPoint,
      syncPolicyDigest: $.data.syncPolicyDigest,
      syncRebuildSeq: $.data.syncRebuildSeq,
      syncRows: $.data.syncRows,
      syncTokensDigest: $.data.syncTokensDigest,
    });

    // The data layer's boot may have read the actor through the whole mount data, which the mount
    // of a restored page doesn't read.
    MountData.drop();
  }

  // Whether this document's data layer is still waiting for its first mount, which is what reads
  // the store. Only a document with a boot data block has one to take in.
  static isIngestPending() {
    return $.data !== null && Hologram.dataLayer?.isStoreRestored === false;
  }

  // Reads the boot data block the server wrote into the first page: a script element of type
  // application/json, which the browser never runs, so the policy never checks it. The runtime
  // checks it instead. In a document with a nonce it takes only the block carrying that nonce, read
  // through the property, since a policy sent in a header blanks the attribute. An element injected
  // into the page cannot carry the nonce, so a forged block is passed over rather than read. A
  // document without a nonce has no policy, and takes the one block there is.
  //
  // The plain fields go on globalThis.Hologram, under the names the rest of the runtime reads them
  // by. A document with no block, which a test document is, sets nothing and holds no boot data.
  static read() {
    $.data = null;
    $.#block = null;
    MountData.holdServerError(null);

    const blocks = Array.from(
      document.querySelectorAll(
        'script[type="application/json"]#hologram-boot-data',
      ),
    );

    if (blocks.length === 0) {
      return;
    }

    const block =
      App.cspNonce === null
        ? blocks[0]
        : blocks.find(
            (element) =>
              element.nonce === App.cspNonce && $.#isNonceable(element),
          );

    if (block === undefined) {
      throw new HologramRuntimeError(
        "The page's boot data could not be read: no boot data block carries the document's nonce",
      );
    }

    const bootData = JSON.parse(block.textContent);

    globalThis.Hologram.assetManifest = bootData.assetManifest;
    globalThis.Hologram.buildDigest = bootData.buildDigest;
    globalThis.Hologram.chunksDigest = bootData.chunksDigest;
    globalThis.Hologram.csrfToken = bootData.csrfToken;
    globalThis.Hologram.identityTag = bootData.identityTag;
    globalThis.Hologram.initialChunkDigests = bootData.chunks;
    globalThis.Hologram.initialPageDigest = bootData.pageDigest;
    globalThis.Hologram.instanceId = bootData.instanceId;
    globalThis.Hologram.instanceToken = bootData.instanceToken;
    globalThis.Hologram.replicaId = bootData.replicaId;
    globalThis.Hologram.replicaToken = bootData.replicaToken;
    globalThis.Hologram.userSeal = bootData.userSeal;

    $.data = bootData;
    $.#block = block;
    MountData.holdServerError(bootData.serverError ?? null);
  }

  // Takes the block the boot data was read from out of the page, which the client render leaves out.
  // The block taken is the very one that was read, since another block, one without the document's
  // nonce, is some other tool's node.
  static removeBlock() {
    $.#block?.remove();
    $.#block = null;
  }

  // Whether the element can be the one the server wrote, as the CSP specification decides whether an
  // element is nonceable: an attribute holding "<script" or "<style" is the trace of an injected
  // unclosed tag that has absorbed the real element's attributes, its nonce among them.
  static #isNonceable(element) {
    return Array.from(element.attributes).every(({name, value}) => {
      const text = `${name} ${value}`.toLowerCase();
      return !text.includes("<script") && !text.includes("<style");
    });
  }
}

const $ = BootData;
