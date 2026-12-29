"use strict";

// The commands whose reply each page still waits for, by the page's epoch. One whose reply
// came still counts until the chunks its action needs are in, for good when one can't be had. Like
// the asynchronous actions a page awaits (see AwaitingActions), a page restored from history takes
// over the list its snapshot saved. They aren't on one list with those, since an action a component
// awaits holds back its other actions, and a command holds back none.
//
// An entry holds the name of the command, as text, and, once its request failed with no whole
// answer, when that was and whether leaving the page is taken to have caused it (see markFailed and
// markFailuresOfLeaving). It's told apart by identity, and it's plain data, since a snapshot of its
// page gets serialized.
export default class AwaitedReplies {
  // How long, in milliseconds, a failure counts as recent. A command whose request failed recently
  // when its page is saved still counts as waiting for its reply, since leaving the page can be what
  // failed it. One that failed longer ago, and not since the visitor started to leave (see
  // dropOldFailures), is taken for the network's: the page was stuck without the reply before it was
  // left, so that's no reason to refuse the page.
  static #RECENT_FAILURE_AGE = 5_000;

  // Made public to make tests easier
  // When beforeunload last fired, by performance.now(), or null when it hasn't in this document. The
  // document can live on for long after it, until the next one's response arrives, or for good, when
  // the leaving is cancelled, the link was a download or the document comes back from the browser's
  // back/forward cache. A later failure of the network's is then taken for one of a leaving that goes
  // on, until beforeunload fires again, which costs the page a fresh load.
  static beforeunloadAt = null;

  // Made public to make tests easier
  // The list of each epoch, created on first use. A page's visit and its restore name the same
  // array, and so does the page's snapshot in memory. A list is never removed, since the snapshots,
  // which are much bigger, are kept for the document's life too.
  static lists = new Map();

  // Adds a command, given by its name as text, to the list of the given epoch and returns its
  // entry.
  static add(epoch, command) {
    const entry = {command: command};

    $.list(epoch).push(entry);

    return entry;
  }

  // Takes the commands whose failure is taken for the network's off the list of the given epoch. It
  // is when it isn't recent, came before the last beforeunload, if any fired, and isn't one that the
  // leaving caused (see markFailed and markFailuresOfLeaving). In place, since the page's snapshots
  // in memory share the list.
  static dropOldFailures(epoch) {
    const now = performance.now();

    for (const entry of [...$.list(epoch)]) {
      const isOldFailure =
        entry.failedAt !== undefined &&
        now - entry.failedAt > $.#RECENT_FAILURE_AGE;

      const isSinceBeforeunload =
        $.beforeunloadAt !== null && entry.failedAt >= $.beforeunloadAt;

      if (isOldFailure && !entry.isFromLeaving && !isSinceBeforeunload) {
        $.remove(epoch, entry);
      }
    }
  }

  // Whether a command on the list is taken to have lost its request to the leaving of a page (see
  // markFailed and markFailuresOfLeaving), so that its reply can't come any more, not even in the
  // document that sent it. One still in flight doesn't count: a document the browser keeps in its
  // back/forward cache can get its reply yet.
  static hasFailureFromLeaving(list) {
    return list.some((entry) => entry.isFromLeaving);
  }

  // Whether beforeunload fired recently, so that a request that fails now is taken to have failed
  // because the visitor is leaving the document: Firefox fails the requests right after
  // beforeunload.
  static hasRecentBeforeunload() {
    return (
      $.beforeunloadAt !== null &&
      performance.now() - $.beforeunloadAt <= $.#RECENT_FAILURE_AGE
    );
  }

  // Whether the list is one of this document's, so that the replies can still come here, but for
  // the commands whose request failed. One read back from storage isn't, unless a restore took it.
  static isLive(list) {
    return [...$.lists.values()].includes(list);
  }

  // The list itself rather than a copy: a snapshot holds it by reference, so a command whose reply
  // comes after the save isn't in it any more.
  static list(epoch) {
    let list = $.lists.get(epoch);

    if (list === undefined) {
      list = [];
      $.lists.set(epoch, list);
    }

    return list;
  }

  // Notes that the entry's request failed. By a clock that never jumps, which only this document can
  // read, and only this document asks how long ago it was.
  //
  // A failure shortly after a beforeunload is taken for one the leaving caused, for good: Firefox
  // fails the requests right after beforeunload, and the visitor can click the link any number of
  // times until the next document's response arrives, each click firing beforeunload again. One that
  // comes later than that is kept only until the save after the next beforeunload, unless the
  // document comes back from the browser's back/forward cache before that beforeunload (see
  // markFailuresOfLeaving).
  static markFailed(entry) {
    entry.failedAt = performance.now();
    entry.isFromLeaving = $.hasRecentBeforeunload();
  }

  // Notes that leaving the document is taken to have failed the commands, of any page, that failed
  // since the last beforeunload. Called when the browser brings the document back from its
  // back/forward cache: that beforeunload is then the leaving's own, so it doesn't matter how long
  // after it a command failed. Where beforeunload never fires, as in Safari on iPhone, nothing tells
  // when the visitor started to leave, so every failure counts, the network's earlier ones too.
  static markFailuresOfLeaving() {
    for (const entry of [...$.lists.values()].flat()) {
      if (
        entry.failedAt !== undefined &&
        ($.beforeunloadAt === null || entry.failedAt >= $.beforeunloadAt)
      ) {
        entry.isFromLeaving = true;
      }
    }
  }

  // Notes that beforeunload fired. Called after the save it makes, which goes by the beforeunload
  // before it: the visitor can have started to leave with that one already.
  static noteBeforeunload() {
    $.beforeunloadAt = performance.now();
  }

  static remove(epoch, entry) {
    const list = $.list(epoch);
    const index = list.indexOf(entry);

    if (index !== -1) {
      list.splice(index, 1);
    }
  }

  // Makes the list a snapshot saved the one of the given epoch, the restored page's. Nothing is
  // known to send a command under that epoch before the restore, but one that was would move into
  // the list rather than be lost.
  static restore(epoch, list) {
    list.push(...$.list(epoch));
    $.lists.set(epoch, list);
  }
}

const $ = AwaitedReplies;
