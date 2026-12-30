"use strict";

import MountGate from "./mount_gate.mjs";
import PageEpochs from "./page_epochs.mjs";
import ScriptRegistry from "./script_registry.mjs";

// Fetches the scripts a page's mount waits for again when they can't be fetched, for as long as the
// page waits for them. PageCode decides which failures are followed by another fetch.
export default class PageCodeRetry {
  // 1 second
  static BASE_DELAY = 1_000;

  // 32 seconds
  static MAX_DELAY = 32_000;

  // Made public to make tests easier
  //
  // The scripts that couldn't be fetched, by digest: the epoch of the page that waits for the script,
  // how many of its fetches failed under that epoch, and the timer of the next one, which has fired
  // already while that fetch is under way. An entry stays when the script loads, and then does
  // nothing.
  static entries = new Map();

  // Made public to make tests easier
  static reset() {
    $.entries.forEach(({timer}) => clearTimeout(timer));
    $.entries.clear();
  }

  // Fetches the given script again after a delay, which doubles with each failed fetch up to a cap.
  // The page that waits for it is the latest one. A failure under another epoch than the script's
  // last one is the first of a page that has just begun to wait. Returns how many fetches of the
  // script failed for the page, this one included.
  static schedule(digest, path) {
    const epoch = PageEpochs.latest();
    const entry = $.entries.get(digest);
    const attempts = entry?.epoch === epoch ? entry.attempts + 1 : 1;

    clearTimeout(entry?.timer);

    const delay = Math.min(
      $.BASE_DELAY * Math.pow(2, attempts - 1),
      $.MAX_DELAY,
    );

    const timer = setTimeout(() => $.#fetchAgain(digest, path, epoch), delay);

    $.entries.set(digest, {attempts, epoch, timer});

    return attempts;
  }

  static #fetchAgain(digest, path, epoch) {
    if (!$.#isAwaited(digest, epoch)) {
      $.entries.delete(digest);
      return;
    }

    ScriptRegistry.request([{digest, path}]);
  }

  // Whether the page of the given epoch still waits for the script. Not told by the count of
  // navigations (see Navigation.count): a click on a link moves it, and when the request for that
  // link's page fails, the visitor is still on this page. The epoch is checked for being dead too,
  // since the digests stay required once the mount is given up (see MountGate.cancel).
  static #isAwaited(digest, epoch) {
    return (
      PageEpochs.latest() === epoch &&
      !PageEpochs.isLeft(epoch) &&
      MountGate.requires(digest)
    );
  }
}

const $ = PageCodeRetry;
