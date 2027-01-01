"use strict";

import Deserializer from "./deserializer.mjs";
import IdentityTracker from "./identity_tracker.mjs";

// What the next mount takes in: the page's mount data, or the marks a restore leaves in its place,
// the position to scroll the page to, and the server exception it is shown for.
export default class MountData {
  // The mount data held for the next mount, or null: a navigation's, held between
  // PageTransition.show and the mount, or the document's, when the data layer's boot read the
  // actor through it. A navigation and its mount are not always adjacent: when the destination's
  // code has not loaded yet the mount runs from the bundle's announcement instead, so the state
  // waits here rather than being passed along.
  static held = null;

  // Whether the next mount reads mount data. False from a restore until its mount, which reads
  // none: the restore put the page's state in place already.
  static isExpected = true;

  // The position a restored page is scrolled to in the frame of its first render, [x, y], or null.
  static scrollPosition = null;

  // The lines of the server exception the page about to mount is shown for, which the server sends
  // only with an error page and only in dev and test. Held apart from the mount data, since a
  // document whose page is restored from a snapshot reads none, and its error page is shown for an
  // exception all the same.
  static #serverError = null;

  // The requested page of an error page's payload or boot data, which carry none for any other
  // page.
  static deserializeRequestedPage(requestedPage) {
    if (requestedPage === undefined) {
      return null;
    }

    return {
      pageModule: Deserializer.deserialize(requestedPage.pageModule),
      pageParams: Deserializer.deserialize(requestedPage.pageParams),
    };
  }

  // Lets go of the held mount data, which no mount is going to read.
  static drop() {
    $.held = null;
  }

  // Makes the next mount one that reads mount data, for a page a navigation brings. What a restore
  // left for the mount was abandoned, or this page wouldn't have come.
  static expectPage() {
    $.scrollPosition = null;
    $.isExpected = true;
  }

  // The mount data of the first page, from its boot data block. Its terms are decoded on each call,
  // not when the block is read.
  static fromBootData(bootData) {
    return {
      actorEntityId: bootData.actorEntityId,
      actorKey: bootData.actorKey,
      componentRegistry: Deserializer.deserialize(bootData.componentRegistry),
      // A loaded document's state was rendered for the identity the document was loaded for.
      identityPeriod: IdentityTracker.documentPeriod,
      isServedState: true,
      pageDigest: bootData.pageDigest,
      pageModule: Deserializer.deserialize(bootData.pageModule),
      pageParams: Deserializer.deserialize(bootData.pageParams),
      requestedPage: $.deserializeRequestedPage(bootData.requestedPage),
      selfEchoes: Deserializer.deserialize(bootData.selfEchoes),
      subReceiptAdds: Deserializer.deserialize(bootData.subReceiptAdds),
      subReceiptDrops: Deserializer.deserialize(bootData.subReceiptDrops),
      syncAnswers: bootData.syncAnswers,
      syncApplied: bootData.syncApplied,
      syncCountTypes: bootData.syncCountTypes,
      syncCounts: bootData.syncCounts,
      syncInverses: bootData.syncInverses,
      syncLazyKeys: bootData.syncLazyKeys,
      syncLazyValues: bootData.syncLazyValues,
      syncLogSeq: bootData.syncLogSeq,
      syncPoint: bootData.syncPoint,
      syncPolicyDigest: bootData.syncPolicyDigest,
      syncRebuildSeq: bootData.syncRebuildSeq,
      syncRows: bootData.syncRows,
      syncTokensDigest: bootData.syncTokensDigest,
    };
  }

  // The mount data of a navigation's page, from its payload. The navigation has decoded the page
  // module already, so it is reused. A payload with no identity period gives a page whose snapshot
  // is never restored.
  //
  // The data-layer values travel as plain JSON rather than as serialized terms, as they do in the
  // boot data block: the local database reads them, not compiled code. A server that predates
  // them sends none, which the mount reads as nothing to ingest.
  static fromPayload(payload, pageModule) {
    return {
      actorEntityId: payload.actorEntityId,
      actorKey: payload.actorKey,
      claimedSubReceipts: payload.claimedSubReceipts ?? null,
      componentRegistry: Deserializer.deserialize(payload.componentRegistry),
      identityPeriod: payload.identityPeriod ?? null,
      isPrefetched: payload.isPrefetched ?? false,
      pageDigest: payload.pageDigest,
      pageModule: pageModule,
      pageParams: Deserializer.deserialize(payload.pageParams),
      requestedPage: $.deserializeRequestedPage(payload.requestedPage),
      selfEchoes: Deserializer.deserialize(payload.selfEchoes),
      subReceiptAdds: Deserializer.deserialize(payload.subReceiptAdds),
      subReceiptDrops: Deserializer.deserialize(payload.subReceiptDrops),
      syncAnswers: payload.syncAnswers,
      syncApplied: payload.syncApplied,
      syncCountTypes: payload.syncCountTypes,
      syncCounts: payload.syncCounts,
      syncInverses: payload.syncInverses,
      syncLazyKeys: payload.syncLazyKeys,
      syncLazyValues: payload.syncLazyValues,
      syncLogSeq: payload.syncLogSeq,
      syncPoint: payload.syncPoint,
      syncPolicyDigest: payload.syncPolicyDigest,
      syncRebuildSeq: payload.syncRebuildSeq,
      syncRows: payload.syncRows,
      syncTokensDigest: payload.syncTokensDigest,
    };
  }

  // Holds a navigation's mount data for its mount.
  static hold(mountData) {
    $.held = mountData;
  }

  // Holds the document's mount data for its mount, unless some is held already, and returns what is
  // held.
  static holdBootData(bootData) {
    return ($.held ??= $.fromBootData(bootData));
  }

  // Makes the next mount the one of a restored page, which reads no mount data and is scrolled to
  // the given position. What a page that never got to mount left behind is dropped, since the
  // restored state takes its place.
  static holdRestored(scrollPosition) {
    $.scrollPosition = scrollPosition;
    $.held = null;
    $.isExpected = false;
  }

  // Holds the lines of the server exception the next page is shown for, null for none.
  static holdServerError(serverError) {
    $.#serverError = serverError;
  }

  // Scrolls a restored page to its position, once. Does nothing for any other page.
  static restoreScroll() {
    if ($.scrollPosition) {
      window.scrollTo($.scrollPosition[0], $.scrollPosition[1]);
      $.scrollPosition = null;
    }
  }

  // Hands the mount its data: what is held, or else the document's, from the given boot data. Let
  // go of here, so that no later mount reads it.
  static take(bootData) {
    const mountData = $.held ?? $.fromBootData(bootData);

    $.held = null;

    return mountData;
  }

  // Marks a restored page's mount as begun, so that the mount after it reads mount data again.
  static takeRestored() {
    $.isExpected = true;
  }

  // Hands the mount the lines of the server exception its page is shown for, or null, and lets go
  // of them.
  static takeServerError() {
    const serverError = $.#serverError;
    $.#serverError = null;

    return serverError;
  }
}

const $ = MountData;
