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
// No tab posts back and forth: a tab posts only when its tracker moves, and a tab that already
// holds the tag only runs the catch-up, which moves no tracker by itself.
export default class IdentityBroadcast {
  static CHANNEL_NAME = "hologram:identity";

  static channel = null;

  static #receiving = false;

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
  static async receive(tag) {
    if (typeof tag !== "string" || IdentityTracker.isOlder(tag)) {
      return;
    }

    if (IdentityTracker.isCurrentTag(tag)) {
      Client.catchUpIdentity({settling: null});
      return;
    }

    if ($.#receiving) {
      return;
    }

    // A message that lands while a run is under way is ignored: the run ends as soon as the
    // tracker moves, whichever tag moves it.
    $.#receiving = true;

    try {
      const held = IdentityTracker.tag;

      for (const delayMs of Client.IDENTITY_ASK_DELAYS_MS) {
        if (delayMs > 0) {
          await new Promise((resolve) => setTimeout(resolve, delayMs));
        }

        // The stream can move the tracker while the run waits, which spares the ask.
        if (IdentityTracker.tag === held) {
          await Client.settleIdentity();
        }

        if (IdentityTracker.tag !== held) {
          Client.catchUpIdentity({settling: null});
          return;
        }
      }
    } finally {
      $.#receiving = false;
    }
  }

  // Opens the channel, in a browser that has one. Also posts the tag the document was rendered
  // for: a document loaded after a login made outside Hologram's client - a plain form post and a
  // redirect - carries the new tag, and the tabs that were open learn of it from that.
  //
  // The channel stays open for the page's life, like the tab group's (see Tabs).
  static start() {
    if (typeof globalThis.BroadcastChannel === "undefined" || $.channel) {
      return;
    }

    $.channel = new BroadcastChannel($.CHANNEL_NAME);
    $.channel.onmessage = (event) => $.receive(event.data);

    IdentityTracker.onChange = (tag) => $.post(tag);

    if (IdentityTracker.tag !== null) {
      $.post(IdentityTracker.tag);
    }
  }

  // Test-only: forgets a run under way.
  static reset() {
    $.#receiving = false;
  }
}

const $ = IdentityBroadcast;
