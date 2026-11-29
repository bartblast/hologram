"use strict";

import Client from "./client.mjs";
import IdentityTracker from "./identity_tracker.mjs";

// Tells the other tabs of this origin each identity tag this tab learns, and has this tab follow a
// change of user one of them tells it of.
//
// The server announces a change of user before the login's response, and so its cookie, reaches the
// browser. A stream whose request carried the previous cookie and that subscribed to the
// announcements just after that one went out runs as the previous user and never hears of the
// change. A reply in the same tab that names the new identity catches it up (see
// Client.catchUpIdentity), but a login made in another tab sends this one no reply, and it would
// keep serving the previous user until it sent a request or its stream dropped.
//
// A tab that hears of a tag it doesn't hold asks the server who is signed in rather than take the
// tag: a tag posted at boot comes from markup rendered earlier, and can be behind a change this tab
// hasn't heard of yet. The post can also come before the login's cookie lands - a tab whose stream
// heard the announcement moves its tracker while the login's reply is still on its way - so the
// first answers can still name the identity this tab holds, and the ask repeats until the answer
// moves the tracker. Then the same catch-up a reply runs decides whether the stream reconnects:
// one that heard the change itself, or serves the user who is signed in, is kept.
//
// The asks end after a few seconds, and a login's reply can take longer. So a tab posts a tag
// again when a response names it after its tracker moved to it some other way: the response came
// with its cookie, so the other tabs' asks now answer the new tag. A tab whose run gave up still
// holds the previous tag, and the second post starts it on a new run. Each move of the tracker
// posts its tag twice at most, and once when a response is what moved it.
//
// No tab posts back and forth: a tab posts only when its tracker moves or a response confirms its
// tag, and a tab that already holds the tag only runs the catch-up, which moves no tracker by
// itself.
export default class IdentityBroadcast {
  static CHANNEL_NAME = "hologram:identity";

  static channel = null;

  // How many times the page has been left. A page brought back from the back/forward cache reads
  // it before its identity check, and opens the channel only if it wasn't left again meanwhile.
  static leaveCount = 0;

  // The tag posted after its cookie landed, while the tracker stays on it. A tag the tracker comes
  // back to is confirmed anew.
  static #confirmedTag = null;

  // The tags posted while a run was under way, in the order they came (see receive).
  static #heardTags = new Set();

  static #receiving = false;

  // Whether the channel was closed for the back/forward cache, to be opened again on the way back.
  static #suspended = false;

  // Takes in the tag a response named, and whether the response moved the tracker to it. Posts it
  // when the tracker holds it and it hasn't been posted since its cookie landed. A tag the
  // response moved the tracker to was posted as it moved, after the cookie.
  static confirm(tag, {moved}) {
    if (
      $.channel === null ||
      !IdentityTracker.isCurrentTag(tag) ||
      tag === $.#confirmedTag
    ) {
      return;
    }

    $.#confirmedTag = tag;

    if (!moved) {
      $.post(tag);
    }
  }

  // Posts a tag to the other tabs. Runs inside IdentityTracker.observe, which runs inside the
  // handling of a reply, a page or a stream frame, so a failing post is dropped rather than failing
  // what took the tag in. A tab isn't sent what it posts itself.
  static post(tag) {
    try {
      $.channel?.postMessage(tag);
    } catch {
      // The other tabs are just not told.
    }
  }

  // Follows a tag another tab posted. Answers once the run it starts, if any, has ended.
  //
  // A tag the tracker already holds still gets the catch-up: what moved the tracker may have been a
  // prefetched page, which leaves the stream alone (see Client.catchUpIdentity). It can cost a
  // stream: a page that took the tag in but takes longer than the catch-up's delay to mount sees
  // the catch-up open a new stream first, and when it mounts before that stream's handshake
  // answers, it opens another one and drops the first. Rare, and nothing is lost but the stream.
  //
  // A tag from before the one the tracker holds gets one ask, not a run: a tab that lags behind
  // posts one as it catches up, but so does a tab whose cookie a late response set back, which the
  // tab has to follow (see Client.settleIdentity). The post came after that tab's response, so
  // the cookie has landed, and the ask checks an older answer again before taking it.
  static async receive(tag) {
    if (typeof tag !== "string") {
      return;
    }

    if (IdentityTracker.isCurrentTag(tag)) {
      Client.catchUpIdentity({settling: null});
      return;
    }

    // A message that lands while a run is under way starts no run of its own: the run ends as
    // soon as the tracker moves, whichever tag moves it. But it can be the post that came after
    // the login's cookie, landing while the run's last ask was out with the previous one, so a
    // run that heard one asks once more before it gives up.
    if ($.#receiving) {
      $.#heardTags.add(tag);
      return;
    }

    $.#receiving = true;

    try {
      const held = IdentityTracker.tag;

      const delays = IdentityTracker.isOlder(tag)
        ? [0]
        : Client.IDENTITY_ASK_DELAYS_MS;

      for (const delayMs of delays) {
        if (delayMs > 0) {
          await new Promise((resolve) => setTimeout(resolve, delayMs));
        }

        // The stream can move the tracker while the run waits, which spares the ask. Named, so that
        // an ask this tab already had out, which can have left before the other tab's response, is
        // followed by another unless the tracker then holds the tag (see Client.settleIdentity).
        if (IdentityTracker.tag === held) {
          await Client.settleIdentity(tag);
        }

        if (IdentityTracker.tag !== held) {
          Client.catchUpIdentity({settling: null});
          return;
        }
      }

      // Named, so that an ask this tab already had out, which can have left before the cookie,
      // is followed by another unless the tracker then holds the tag (see Client.settleIdentity).
      for (const heard of $.#heardTags) {
        $.#heardTags.delete(heard);

        await Client.settleIdentity(heard);

        if (IdentityTracker.tag !== held) {
          Client.catchUpIdentity({settling: null});
          return;
        }
      }
    } finally {
      $.#receiving = false;

      // A tag heard during the run that the tracker didn't move to gets a run of its own: the run
      // ended on another tag, say one the stream moved the tracker to while it waited, or one a
      // tab that lags behind posted after it. Each one is kept, since a later one can be older.
      const heard = [...$.#heardTags].filter(
        (tag) => tag !== IdentityTracker.tag,
      );

      $.#heardTags.clear();

      for (const tag of heard) {
        await $.receive(tag);
      }
    }
  }

  // Opens the channel again for a page the browser brings back from its back/forward cache, once
  // the identity has been checked, and posts the tag that check left. Takes the leave count read
  // before the check: a page left again meanwhile is back in the cache, and stays closed until
  // it's brought back next. Does nothing unless suspend closed the channel.
  static resume(leaveCount) {
    if (!$.#suspended || leaveCount !== $.leaveCount) {
      return;
    }

    $.#suspended = false;
    $.start();
  }

  // Opens the channel, in a browser that has one. Also posts the tag the document was rendered
  // for: a document loaded after a login made outside Hologram's client - a plain form post and a
  // redirect - carries the new tag, and the tabs that were open learn of it from that. The
  // document came with its cookie, so the post confirms the tag.
  //
  // The channel stays open while the page is shown (see suspend).
  static start() {
    if (typeof globalThis.BroadcastChannel === "undefined" || $.channel) {
      return;
    }

    $.channel = new BroadcastChannel($.CHANNEL_NAME);
    $.channel.onmessage = (event) => $.receive(event.data);

    IdentityTracker.onChange = (tag) => {
      $.#confirmedTag = null;
      $.post(tag);
    };

    $.#confirmedTag = IdentityTracker.tag;

    if (IdentityTracker.tag !== null) {
      $.post(IdentityTracker.tag);
    }
  }

  // Closes the channel when the page is left: an open BroadcastChannel can keep a page out of the
  // browser's back/forward cache, and it can be the page's only one, as the tab group opens its
  // own only with a durable store (see Tabs). A tag the tracker moves to meanwhile isn't posted.
  static suspend() {
    $.leaveCount += 1;

    if ($.channel === null) {
      return;
    }

    $.channel.close();
    $.channel = null;
    $.#suspended = true;
  }

  // Test-only: forgets a run under way, the confirmed tag, the leaves and a suspension.
  static reset() {
    $.#confirmedTag = null;
    $.#heardTags.clear();
    $.leaveCount = 0;
    $.#receiving = false;
    $.#suspended = false;
  }
}

const $ = IdentityBroadcast;
