"use strict";

import BrowserLocation from "./browser_location.mjs";
import Client from "./client.mjs";
import Hologram from "./hologram.mjs";
import IdentityBroadcast from "./identity_broadcast.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import Sse from "./sse.mjs";

// Which user and identity period the page on screen, its actions and the payloads it gets belong
// to.
export default class PageUser {
  // The identity period the page on screen was produced in (see IdentityTracker): the one its
  // server response arrived in, or for a restored page the one its snapshot answers for. The
  // page's snapshot is stamped with it.
  static identityPeriod = null;

  // The epoch the next mount runs under and the count of changes of the logged-in user when that
  // epoch began: {epoch, actorKeyChanges}, noted where a navigation starts the epoch its page
  // mounts under (see noteMountEpochStart). Null until a navigation notes one.
  static #mountEpochStart = null;

  // The change of user the last mount made, when it took up a page the server rendered for another
  // user: {epoch, before, after}, the mounted page's epoch, the count of changes of the logged-in
  // user when that epoch began and the count once the mount took in its data. What that page's own
  // scripts dispatched during the transition was stamped before the count moved, by the mount or by
  // the tab taking up the page's user while its code loaded, and still runs (see isCurrent). A
  // pushed action isn't the page's own and isn't kept. Null when the user didn't change since the
  // epoch began.
  static #mountedChange = null;

  // How many times the logged-in user changed (see LocalDatabase.actorKeyChanges). An app with no data
  // layer has no logged-in user to follow, so the count never moves.
  static actorKeyChanges() {
    return Hologram.dataLayer?.actorKeyChanges() ?? 0;
  }

  // The count of changes of the logged-in user a mount under the given epoch counts from: the one
  // noted when the epoch began (see noteMountEpochStart), or the count now when none was.
  static changesBeforeMount(epoch) {
    return $.#mountEpochStart?.epoch === epoch
      ? $.#mountEpochStart.actorKeyChanges
      : $.actorKeyChanges();
  }

  // Asks the server who is logged in now, and loads the page afresh when that is another identity
  // than the one the tab knew. Run for a document the browser brings back from its back/forward
  // cache, which is exactly as it was left, page and runtime state included, while the identity
  // can have changed in the meantime: a logout in a document loaded after it, for one. A page for
  // a logged-in user is sent so that the browser keeps none, but an app can set its own caching,
  // and a page for no logged-in user is kept. With no answer the page stays as it is.
  static async checkIdentity() {
    const period = IdentityTracker.period;
    const identityTag = await Client.fetchIdentityTag();
    const heldTag = IdentityTracker.tag;
    const currentPeriod = IdentityTracker.observe(identityTag);

    // The channel opens again without a post (see IdentityBroadcast.resume).
    IdentityBroadcast.confirm(identityTag, {moved: identityTag !== heldTag});

    if (currentPeriod !== period) {
      BrowserLocation.reload();
    }
  }

  // Starts the identity tracker on the identity the server rendered the document for, and the seal
  // of its user, from the boot data: the responses that follow are compared with it.
  static initIdentity() {
    IdentityTracker.init(
      globalThis.Hologram.identityTag,
      globalThis.Hologram.userSeal,
    );
  }

  // Whether an action stamped with the given epoch and count of changes of the logged-in user was
  // dispatched for the user the tab follows now. It was when no user change happened since, and when
  // the only changes since are the tab taking up the user of the page it was dispatched for, during
  // that page's transition (see #mountedChange) - however many times the count moved on the way,
  // since all the page's scripts dispatched then was for the page's user. An action that needs the
  // exact count counts only when no user change happened since: a pushed one, sent for the user the tab
  // followed when it arrived, not for the page, and one from a process, which works for the user in
  // its origin (see originOf). An action with a null count is for whoever is logged in (see
  // ActionScheduler.schedulePushed).
  static isCurrent(epoch, actorKeyChanges, needsExactCount = false) {
    const current = $.actorKeyChanges();

    if (actorKeyChanges === null || actorKeyChanges === current) {
      return true;
    }

    const change = $.#mountedChange;

    // A stamp never exceeds the current count, so one from the change's start on is within it.
    return (
      !needsExactCount &&
      change !== null &&
      change.epoch === epoch &&
      actorKeyChanges >= change.before &&
      change.after === current
    );
  }

  // Whether a payload was described for an identity that has since changed: a prefetch kept across
  // a logout, or a response that left the server before one. A payload stamped with no period
  // predates stamping.
  static isOfEndedIdentity(payload) {
    return (
      payload.identityPeriod !== null &&
      payload.identityPeriod !== undefined &&
      !IdentityTracker.isCurrent(payload.identityPeriod)
    );
  }

  // The origin of a process that works for the page of the given epoch (see erts/process.mjs): the page,
  // and the user as of now. Plain data, so that it can be posted to a worker.
  static originOf(epoch) {
    return {epoch: epoch, actorKeyChanges: $.actorKeyChanges()};
  }

  // Records whether the user changed between the count a mount counts from (see changesBeforeMount)
  // and now, when the mount has taken in its data (see #mountedChange).
  static noteMount(epoch, changesBefore) {
    const changesAfter = $.actorKeyChanges();

    $.#mountedChange =
      changesAfter === changesBefore
        ? null
        : {epoch: epoch, before: changesBefore, after: changesAfter};
  }

  // Notes the count of changes of the logged-in user as the given epoch, the one a navigation's
  // page mounts under, begins (see #mountEpochStart).
  static noteMountEpochStart(epoch) {
    $.#mountEpochStart = {epoch: epoch, actorKeyChanges: $.actorKeyChanges()};

    // The last mount's change of user is spent: what was dispatched for its page now belongs to a
    // page that has been left.
    $.#mountedChange = null;
  }

  // Makes the page on screen the one of the given identity period, whose user and receipts it
  // brings.
  static takePeriod(identityPeriod) {
    $.identityPeriod = identityPeriod;
    $.#recordPageUserSeal(identityPeriod);
    $.#recordReceiptsPeriod(identityPeriod);
  }

  // The page on screen acts for the user its period's responses were made for, whose seal its
  // commands carry, so that a command refused by the CSRF check is answered according to that user.
  static #recordPageUserSeal(identityPeriod) {
    globalThis.Hologram.pageUserSeal = IdentityTracker.sealOf(identityPeriod);
  }

  // The receipts the page brought were issued for the identity it was rendered for, and a page
  // that came with no period leaves it to the last handshake (see Sse.receiptsPeriod).
  static #recordReceiptsPeriod(identityPeriod) {
    if (identityPeriod !== null && identityPeriod !== undefined) {
      Sse.receiptsPeriod = identityPeriod;
    }
  }
}

const $ = PageUser;
