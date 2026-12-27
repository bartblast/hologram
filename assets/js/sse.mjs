"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import App from "./app.mjs";
import Client from "./client.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Config from "./config.mjs";
import DatabaseNotice from "./database_notice.mjs";
import Deserializer from "./deserializer.mjs";
import GlobalRegistry from "./global_registry.mjs";
import Hologram from "./hologram.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import LiveReload from "./live_reload.mjs";
import Logger from "./logger.mjs";
import MountedPage from "./mounted_page.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageTransition from "./page_transition.mjs";
import PageUser from "./page_user.mjs";
import PendingActions from "./pending_actions.mjs";
import Serializer from "./serializer.mjs";
import Type from "./type.mjs";

export default class Sse {
  static BASE_RECONNECT_DELAY = 250;
  static HANDSHAKE_PATH = "/hologram/sse/handshake";

  // A stream with no heartbeat for this many intervals is dead. The real bound is one
  // interval plus the heartbeat's delivery delay (network latency, and whatever the
  // server's pump is writing ahead of it), and the delay is a property of the
  // deployment, not of Hologram. Two is policy: the first heartbeat may be late, the
  // second missing one is the verdict.
  static HEARTBEAT_TIMEOUT_INTERVALS = 2;

  // How long a broadcast is held for (see #held), so that none runs long after it was sent.
  static HELD_BROADCAST_MAX_MS = 10_000;

  static MAX_RECONNECT_DELAY = 5_000;

  // How many answered handshakes can put off a reload for expired receipts while a tab still holds
  // unsent writes only in memory. On the reconnect backoff that's a little over 40 seconds. It's a
  // limit because a write the server keeps refusing never leaves, and the tab has no live stream
  // until it reloads. A send that is out when it's reached is still waited for, since a big batch
  // can take longer to upload (see Writes.send).
  static MAX_RELOAD_DEFERRALS = 12;

  // How many broadcasts the client remembers running (see #ranBroadcasts).
  static MAX_REMEMBERED_BROADCASTS = 1_000;

  static RECONNECT_BACKOFF_FACTOR = 2;
  static RECONNECT_JITTER = 0.25;

  // How long a new stream waits for a retired one that is still connecting (see
  // #awaitRetiredConnects).
  static RETIRED_CONNECT_WAIT_MS = 2_000;

  // How long a retired stream is kept once the new one has opened, for a node on an earlier release,
  // which doesn't end the stream another node took over.
  static RETIRED_GRACE_MS = 1_000;

  // How long a retired stream is kept at most. Over HTTP/1.1 it holds one of the few connections the
  // browser allows per origin, and could keep the handshake of the new one from going out.
  static RETIRED_MAX_MS = 10_000;

  static SSE_PATH = "/hologram/sse";

  // How long a stream has to last before the client forgets the failures that preceded
  // it. Opening is not enough: the server sends the 200 before the work that can kill
  // the stream runs, so a doomed connection still opens.
  //
  // The only hard requirement is that it exceed the time a doomed stream takes to die,
  // which is milliseconds - the death follows the 200 in the same request. Everything
  // above that is policy, and this is set to MAX_RECONNECT_DELAY's 5 s for one
  // property: a stream that dies sooner than the longest retry delay can never clear
  // the count, so a connection that keeps dying right after opening climbs to the
  // ceiling and stays there rather than retrying at the floor forever. The two are
  // kept as separate numbers because they answer separate questions - how hard may we
  // retry, and how long until we trust - and should be free to move apart.
  static STABLE_CONNECTION_MS = 5_000;

  static eventSource = null;
  static heartbeatIntervalMs = null;
  static heartbeatTimer = null;

  // Whether the page has asked for the stream, which it does once it is first mounted.
  static isStarted = false;

  // Whether the page has been left: from pagehide until the browser brings the page back
  // from its back/forward cache, if it ever does.
  static isSuspended = false;

  // The identity period the receipts this tab holds were issued for: the one of the page that
  // brought them, or of the last handshake, whichever came later. A page mounted for a new identity
  // holds its receipts before any handshake under it answers, and a page the identity changed under
  // gets the new identity's from the handshake after. Once it has ended, the receipts were issued
  // for an identity the tab has left, and the server is right to refuse them.
  static receiptsPeriod = null;

  static reconnectAttempts = 0;

  // How many times a refused tab asks for an identity after the signed-in user changed (see
  // askForReplica). With the reconnect delays they span about 13 seconds.
  static MAX_REPLICA_ASKS = 6;

  // Tells apart the latest askForReplica() from one it replaced.
  static replicaAskId = 0;

  // Whether an askForReplica() is under way, or was when the page was left.
  static isAskingForReplica = false;

  // How many handshakes in a row have put off a reload (see MAX_RELOAD_DEFERRALS).
  static reloadDeferrals = 0;

  // The pending retry after a stream died, held so a deliberate restart can call it off - the same
  // bookkeeping `Connection` keeps for the websocket's.
  static reconnectTimer = null;

  // Tells apart a connect() run that suspend() or reconnect() has overtaken from the current one: a
  // handshake in flight when the page is left must neither open a stream nor schedule a retry, and
  // one a deliberate restart replaced would close the stream that restart opens.
  static runId = 0;

  static stabilityTimer = null;

  // The broadcasts retired streams delivered for a user before a handshake said who the user is, each
  // as {broadcast, epoch, heldAt} (see #receiveBroadcast). They outlive their stream, since it can end
  // before that handshake answers, and no other copy comes of one sent before the new stream
  // subscribed.
  static #held = [];

  // The latest identity the tab heard of, as {actorKey, identityTag} (see noteIdentity).
  static #identity = null;

  // Sets the deadline of the last handshake started, null when it's over (see limitHandshake).
  static #limitPending = null;

  // The callers of reattach() still waiting to hear whether a stream opened (see reattach).
  static #openWaiters = [];

  // The components each of the latest broadcasts was scheduled for, by the broadcast's id, oldest
  // first, each with {actorKeyChanges, epoch, hasRun}: the count of changes of the logged-in user it
  // was scheduled under (null for any user), the page it was scheduled on, and whether it has run.
  // The stream being replaced and the one replacing it can both deliver a broadcast, and it must run
  // once per component. It's kept across streams, since the second copy can come late.
  static #ranBroadcasts = new Map();

  // The streams reconnect() replaced that still deliver until the new one takes over, each with its
  // timers and what settles the wait for it to connect (see #awaitRetiredConnects).
  static #retiring = new Map();

  // Who the last accepted handshake said the stream serves, as {actorKey}. Null while a new handshake
  // is due or on its way, from a reconnect() or a scheduled retry until it's accepted: the tab can't
  // tell yet whose broadcasts a retired stream may run.
  static #servedUser = null;

  // Exponential backoff with ±RECONNECT_JITTER noise. Mirrors the established
  // pattern in `Hologram.Connection` so consecutive SSE reconnect failures
  // don't hammer the handshake endpoint.
  static computeReconnectDelay(attempts) {
    const baseDelay = Math.min(
      $.BASE_RECONNECT_DELAY *
        Math.pow($.RECONNECT_BACKOFF_FACTOR, attempts - 1),
      $.MAX_RECONNECT_DELAY,
    );

    const jitterRange = baseDelay * $.RECONNECT_JITTER;

    return baseDelay + (Math.random() * 2 - 1) * jitterRange;
  }

  // Browsers never surface a dead stream that was not closed (a killed HTTP/2 stream
  // on Bandit, a proxy dropping the upstream, a NAT forgetting the connection), so the
  // client keeps its own clock: every heartbeat pushes the deadline, and a missed one
  // ends the stream the way a browser-reported error does.
  static armHeartbeatWatchdog() {
    clearTimeout($.heartbeatTimer);

    $.heartbeatTimer = setTimeout(
      () => $.handleStreamLoss("heartbeat timeout"),
      $.heartbeatIntervalMs * $.HEARTBEAT_TIMEOUT_INTERVALS,
    );
  }

  static buildHandshakePayload() {
    const receipts = Array.from(
      App.subscriptionReceiptRegistry.entries.values(),
    ).map((triple) => Type.tupleGet(triple, 2));

    const entries = [
      [Type.atom("instance_id"), Type.bitstring(App.instanceId)],
      [Type.atom("receipts"), Type.list(receipts)],
      // A string key, as in Client.buildPageRequestPayload.
      [Type.bitstring("instance_token"), Type.bitstring(App.instanceToken)],
    ];

    const presented = Hologram.dataLayer?.replicaToReplace();

    if (presented) {
      entries.push(
        [Type.atom("replica_id"), Type.bitstring(presented.id ?? "")],
        [Type.atom("replica_token"), Type.bitstring(presented.token ?? "")],
      );
    }

    return Type.map(entries);
  }

  // Asks for an identity again after the signed-in user changed, for a tab the server refused one.
  // The stream hears of a sign-in before the response carrying the new session cookie reaches the
  // browser, so the first answers can still be refusals under the old cookie. The open stream is
  // left alone while asking: the server has already moved it to the new user, and a stream opened
  // under the old cookie would serve the previous user's rows. It is replaced once a pair arrives,
  // since its greeting names the identity it serves.
  static async askForReplica() {
    const askId = ++$.replicaAskId;

    const isOver = () =>
      askId !== $.replicaAskId || !Hologram.dataLayer?.replicaToReplace();

    $.isAskingForReplica = true;

    try {
      for (let attempt = 1; attempt <= $.MAX_REPLICA_ASKS; attempt++) {
        await new Promise((resolve) =>
          setTimeout(resolve, $.computeReconnectDelay(attempt)),
        );

        if (isOver()) return;

        // A request that never answers is given up on, or it would hold back the asks after it.
        const controller = new AbortController();

        const deadline = setTimeout(
          () => controller.abort(),
          Config.writeTimeoutMs,
        );

        try {
          const response = await fetch($.HANDSHAKE_PATH, {
            method: "POST",
            headers: {"Content-Type": "application/json"},
            body: Serializer.serialize($.buildHandshakePayload(), "server"),
            signal: controller.signal,
          });

          if (!response.ok) continue;

          const {replica} = await response.json();

          if (isOver()) return;

          if (replica) {
            Hologram.dataLayer.takeReplica(replica);

            return $.reconnect();
          }
        } catch {
          // No answer is one more try gone, as a refusal is.
        } finally {
          clearTimeout(deadline);
        }
      }
    } finally {
      // An ask the page's leaving cut short stays marked, so resume() starts another.
      if (askId === $.replicaAskId) $.isAskingForReplica = false;
    }
  }

  // Closes the stream there is.
  static closeStream() {
    $.eventSource?.close();
    $.#leaveStream();
  }

  // Deps: [:maps.get/2]
  static async connect() {
    const runId = $.runId;
    const isStale = () => runId !== $.runId;

    // A tab with no identity to send under, waiting for one or refused one, one whose identity the
    // server refused with none to switch to, one that followed a change of user and dropped the
    // previous user's, or one whose last handshake came with a cookie behind the identity it
    // follows, holds its writes until a handshake brings it. One holding unsent writes may have to
    // put off a reload over this answer, and one that already has needs the answer to decide it.
    // One catching up with a change of user hears of it only from this answer. For those, a
    // handshake that never answers is given up on and tried again.
    const controller = new AbortController();

    const presented = Hologram.dataLayer?.replicaToReplace();

    let deadline = null;

    const limit = () => {
      deadline ??= setTimeout(() => controller.abort(), Config.writeTimeoutMs);
    };

    $.#limitPending = limit;

    if (
      presented ||
      Hologram.dataLayer?.awaitsPair() ||
      Hologram.dataLayer?.awaitsFreshPair() ||
      Hologram.dataLayer?.catchesUp() ||
      Hologram.dataLayer?.waitsForCookie() ||
      Hologram.dataLayer?.holdsUnsentWrites() ||
      $.reloadDeferrals > 0
    ) {
      limit();
    }

    try {
      const presentedReceipts = new Map(
        App.subscriptionReceiptRegistry.entries,
      );

      // Read together with the receipts, which the stream's subscriptions start from. A switch
      // numbered while the handshake is on its way is newer than they are.
      const switchNumber = Client.switchNumber;

      const receiptsPeriod = $.#receiptsPeriod();

      const response = await fetch($.HANDSHAKE_PATH, {
        method: "POST",
        headers: {"Content-Type": "application/json"},
        body: Serializer.serialize($.buildHandshakePayload(), "server"),
        signal: controller.signal,
      });

      if (isStale()) return;

      if (!response.ok) {
        Logger.debug(`SSE handshake error: ${response.status}`);
        $.scheduleReconnect();
        return;
      }

      const {
        actorEntityId,
        actorKey,
        handshakeId,
        heartbeatIntervalMs,
        identityTag,
        refreshedReceipts: serializedRefreshed,
        replica,
        replicaRefused,
        sessionReplica,
      } = await response.json();

      if (isStale()) return;

      // Before the receipts are judged: a tab the handshake moves to another user moves its
      // identity period, so the previous user's receipts the server refused are dropped rather than
      // taken for receipts that expired. A cookie behind the identity the tab follows opens no
      // stream, records no period and changes no receipts: it isn't the session the tab is in, and
      // the follow opens a new stream once the server says who is (see DataLayer.takeHandshake).
      const opens =
        Hologram.dataLayer?.takeHandshake({
          actorEntityId,
          actorKey,
          identityTag,
          replica: sessionReplica,
        }) ?? true;

      // The follow can have opened a new stream already.
      if (isStale() || !opens) return;

      $.#takeServedUser({actorKey, identityTag});

      const refreshed = Deserializer.deserialize(serializedRefreshed);

      // Before the greeting, so the stream opens under the identity this tab will send with. The
      // sender is woken here rather than when the stream opens: a proxy can block the stream while
      // writes still get through.
      const sending = Hologram.dataLayer?.takeReplica(
        replica,
        replicaRefused === true,
        presented?.id,
      );

      if (IdentityTracker.period !== receiptsPeriod) {
        $.#dropRefusedReceipts(presentedReceipts, refreshed);
      } else if (presentedReceipts.size > 0 && Type.isEmptyList(refreshed)) {
        // A write held for that identity exists only in this tab's memory, so it goes out before
        // the page does. A sender that failed says so in the check below.
        await sending?.catch(() => {});

        if (isStale()) return;

        if (
          Hologram.dataLayer?.holdsUnsentWrites() &&
          ($.reloadDeferrals < $.MAX_RELOAD_DEFERRALS ||
            Hologram.dataLayer.isSending())
        ) {
          $.reloadDeferrals++;
          $.scheduleReconnect();
          return;
        }

        window.location.reload();
        return;
      }

      $.receiptsPeriod = IdentityTracker.period;
      $.reloadDeferrals = 0;

      App.subscriptionReceiptRegistry.refreshStreamed(refreshed);
      $.heartbeatIntervalMs = heartbeatIntervalMs;

      if ($.#connectingRetired().length > 0) {
        await $.#awaitRetiredConnects(isStale);

        if (isStale()) return;

        // A batch refused during the wait asked for a fresh pair, which only a handshake brings, and
        // this one was already over. Nothing failed, so there's no backoff. The new connect finds no
        // retired stream still connecting, so it doesn't wait here again.
        if (Hologram.dataLayer?.awaitsFreshPair()) {
          return $.reconnect();
        }
      }

      // Still waiting after an answer: it came from a node of an older build during a deploy, or
      // from a handshake that started before this tab asked. Writes are held until one brings the
      // identity, so this asks again.
      if (Hologram.dataLayer?.wantsReplica()) {
        $.scheduleReconnect();
        return;
      }

      // An app without a data model greets with nothing, the way a tab that does not lead does.
      const greeting =
        Hologram.dataLayer?.buildStreamGreeting(MountedPage.module()) ?? {};

      const params = new URLSearchParams({
        instance_id: App.instanceId,
        handshake_id: handshakeId,
        switch_number: switchNumber,
        ...greeting,
      });

      // The stream this one replaces can be on another node, which has to hand its subscriptions
      // over.
      if ($.#retiring.size > 0) {
        params.set("replaces", "1");
      }

      // Whatever was here goes first. Two connects can be in flight at once, like a page's first
      // one and a retry a dying stream scheduled, and the second to arrive would otherwise leave
      // the first's stream open with nothing referring to it, delivering every action and every
      // frame a second time.
      $.closeStream();

      const source = new EventSource(`${$.SSE_PATH}?${params}`);
      $.eventSource = source;

      // A retired stream goes on delivering actions, broadcasts, and receipts added and dropped. The
      // rest is only for the current one: the data layer has left the retired one's sync session, its
      // heartbeat says nothing of the current one, and a live reload event reaches both. A receipt it
      // refreshes can be the previous user's, and would replace the one the new user got for the same
      // subscription.
      const currentOnly = {
        addEventListener: (type, listener) =>
          source.addEventListener(type, (event) => {
            if (source === $.eventSource) listener(event);
          }),
      };

      // An action or a broadcast arrives as JSON holding the serialized term and the digests of the
      // chunks the struct types in it need, which are loaded before the action runs (see
      // ActionScheduler.schedulePushed). The other events carry the serialized term alone.
      source.addEventListener("action", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const {action: serializedAction, chunks} = JSON.parse(event.data);
        const action = Deserializer.deserialize(serializedAction);
        const target = Erlang_Maps["get/2"](Type.atom("target"), action);

        // Hologram realtime is fire-and-forget: silently drop actions
        // targeting cids that are not mounted on this client, as Client.sendCommand
        // drops a reply's self echoes. Keeps the dispatcher's strict contract
        // intact for a reply's next action (where a missing cid is a real bug
        // worth surfacing).
        if (!ComponentRegistry.isCidRegistered(target)) {
          return;
        }

        ActionScheduler.schedulePushed(action, chunks);
      });

      source.addEventListener("add_sub_receipts", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const receipts = Deserializer.deserialize(event.data);

        // The event's id is the grant's id on the server.
        App.subscriptionReceiptRegistry.mergeStreamed(
          receipts,
          Type.list(),
          Number(event.lastEventId),
          handshakeId,
          source !== $.eventSource,
        );
      });

      source.addEventListener("broadcast", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        $.#receiveBroadcast(source, JSON.parse(event.data));
      });

      // Live reload events carry plain JSON, when they carry anything, rather than serialized
      // terms: the server builds them outside any page, from a compile error and a list of
      // page names.
      currentOnly.addEventListener("compilation_error", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        LiveReload.showErrorOverlay(JSON.parse(event.data));
      });

      currentOnly.addEventListener("compiled", () => {
        LiveReload.hideErrorOverlay();
      });

      // The code compiled, but the dev database isn't in step with it: the page is paused behind the
      // dev database notice, which the page's own runtime doesn't run. It comes in place of a
      // compiled event, so the compilation error overlay goes too.
      currentOnly.addEventListener("database_mismatch", () => {
        LiveReload.hideErrorOverlay();
        DatabaseNotice.mount(document, {
          csrfToken: () => globalThis.Hologram.csrfToken,
          userSeal: () => globalThis.Hologram.pageUserSeal,
          takeRefusal: (response, sentToken, mayRecover, sentSeal) =>
            Client.takeRefusal(response, sentToken, mayRecover, sentSeal),
        });
      });

      currentOnly.addEventListener("css_changed", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        LiveReload.swapStylesheets(JSON.parse(event.data));
      });

      source.addEventListener("drop_sub_receipts", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const keys = Deserializer.deserialize(event.data);
        App.subscriptionReceiptRegistry.mergeStreamed(Type.list(), keys);
      });

      currentOnly.addEventListener("heartbeat", () => {
        $.armHeartbeatWatchdog();

        // The one wake-up that comes with nothing happening (see DataLayer.streamBeat).
        Hologram.dataLayer?.streamBeat();
      });

      currentOnly.addEventListener("refresh_sub_receipts", (event) => {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        const refreshed = Deserializer.deserialize(event.data);
        App.subscriptionReceiptRegistry.refreshStreamed(refreshed);
      });

      Hologram.dataLayer?.listenToStream(currentOnly);

      currentOnly.addEventListener("reload", (event) => {
        LiveReload.handleReload(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          JSON.parse(event.data),
          MountedPage.module(),
          MountedPage.requestedPageModule(),
          PageTransition.loadingPageModule,
        );
      });

      source.onopen = () => {
        if (source !== $.eventSource) {
          $.#retiring.get(source)?.settleConnect();
          return;
        }

        $.#limitRetired();

        // Not before it opens: the server takes a request that names another stream than its own as
        // sent before that one opened (see SubscriptionReceiptRegistry.lastGrant).
        App.subscriptionReceiptRegistry.startStream(handshakeId);

        GlobalRegistry.set("sseConnected?", true);
        $.armHeartbeatWatchdog();

        $.#settleOpenWaiters(true);

        // The one signal that actually means the network is worth trying again (see
        // DataLayer.streamOpened).
        Hologram.dataLayer?.streamOpened();

        // Opening reports liveness. Clearing the failure count is a separate judgement
        // the stream has to earn by lasting, so one that opens and dies still counts as
        // a failed attempt and the delay after it grows.
        $.stabilityTimer = setTimeout(() => {
          $.reconnectAttempts = 0;
        }, $.STABLE_CONNECTION_MS);
      };

      // JS-driven reconnect: native EventSource auto-reconnect would re-use
      // the original URL with the now-stale single-use handshake_id and
      // produce a 4xx loop. Close the failed connection and re-run the
      // handshake protocol from scratch after an exponential backoff delay.
      // No retry cap: the receipt-expiry path inside `connect()` handles the
      // "give up and reload" case organically once stored receipts age out.
      //
      // A retired stream is only closed: the new one is on its way already.
      source.onerror = (event) => {
        if (source === $.eventSource) {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          $.handleStreamLoss(event.type);
        } else {
          $.#closeRetired(source);
        }
      };
    } catch (error) {
      // Leaving the page aborts a handshake in flight.
      if (isStale()) return;

      Logger.debug(`SSE handshake error: ${error}`);
      $.scheduleReconnect();
    } finally {
      clearTimeout(deadline);

      if ($.#limitPending === limit) {
        $.#limitPending = null;
      }

      // A connect another one overtook leaves the waiters to it, and so does one that ends with no
      // stream but a retry scheduled: the waiters wait for the retry's stream, up to their own
      // deadline (see reattach). One that ends with nothing scheduled ends the wait: a follow once
      // the server says who the tab is comes later than a caller can be kept waiting for.
      if (!isStale() && !$.hasStream() && $.reconnectTimer === null) {
        $.#settleOpenWaiters(false);
      }
    }
  }

  // A stream is over whether the browser reported it or the heartbeat watchdog did:
  // stop trusting it, close it, and re-run the handshake protocol after a backoff.
  static handleStreamLoss(reason) {
    Logger.debug(`SSE stream lost: ${reason}`);

    $.closeStream();

    // The waiters for a stream that died before it opened wait for the retry's (see reattach).
    $.scheduleReconnect();
  }

  // Whether there is a stream, open or opening. Its handshake is over, and without a reconnect the
  // next one comes only once it is lost. Without a stream a handshake is on its way or scheduled, or
  // comes with start() or resume(), or the connect waits for a retired stream and then sees for
  // itself whether another one is needed.
  static hasStream() {
    return (
      $.eventSource !== null && $.eventSource.readyState !== EventSource.CLOSED
    );
  }

  // Sets a deadline on the handshake on its way, if there is one without, for a tab that came to
  // wait for its answer only after it started (see connect).
  static limitHandshake() {
    $.#limitPending?.();
  }

  // Takes in who the server says is signed in, from an accepted handshake or from the data layer as it
  // follows a change of user (see DataLayer.followIdentity), and drops the held broadcasts of anyone
  // else. The same user under another tag has logged out and in again in the meantime, even if the tab
  // never heard of the logout, so nothing held from before it runs. A handshake the data layer refused
  // isn't taken in: its cookie is behind, and can name who was there before a login.
  static noteIdentity({actorKey, identityTag}) {
    const owner = actorKey ?? null;
    const isSameUser = $.#identity?.actorKey === owner;
    const previousTag = isSameUser ? $.#identity.identityTag : null;

    // A server on an earlier release can name no tag.
    const tag = identityTag ?? previousTag;

    const isBackAgain = previousTag !== null && tag !== previousTag;

    $.#held = isBackAgain
      ? []
      : $.#held.filter(({broadcast}) => broadcast.owner === owner);

    $.#identity = {actorKey: owner, identityTag: tag};

    if ($.#servedUser !== null) {
      $.#servedUser = {actorKey: owner};
    }
  }

  // Replaces the stream with a new one, for a client whose greeting has changed since it
  // connected - a replica whose identity was refused and replaced is the case that needs it. The
  // server decides what a stream serves from what it was greeted with, so a client that becomes
  // somebody else mid-page has to say so, and the only place it says anything is the connect.
  //
  // Deliberate rather than a failure, which is why the attempt counter is left alone and no backoff
  // applies: nothing went wrong, and the delay a failing stream has earned is not this one's to
  // serve.
  // Answers the connect's own promise, so a caller that wants to know the new stream is up can
  // wait for it. Nothing in the framework does - a replaced stream is opened and forgotten.
  //
  // The stream there is goes on delivering until the new one takes over, so that no broadcast sent
  // in between is lost (see #retireStream). With `closeFirst` it's closed at once, for a caller that
  // needs the server to bind the receipts the handshake presents rather than keep the subscriptions
  // of the stream before.
  //
  // A page that has been left opens no stream: resume() connects, with the greeting of that
  // moment, if the browser brings the page back.
  static reconnect({closeFirst = false} = {}) {
    if ($.isSuspended) return Promise.resolve();

    // A retry the dying stream had already scheduled is called off, or it would open a second
    // stream on top of this one a moment later.
    clearTimeout($.reconnectTimer);
    $.reconnectTimer = null;

    // So is a handshake still on its way: it was made with the session as it was, and answering
    // last it would replace this stream with its own.
    $.runId++;

    if (closeFirst) {
      $.closeStream();
      $.#closeAllRetired();
    } else {
      $.#retireStream();
    }

    $.eventSource = null;
    $.#servedUser = null;
    $.runId++;

    return $.connect();
  }

  // Opens the stream again under the session the browser holds now, and answers whether it opened,
  // for a tab whose browser moved to another session: the server attaches the tab's instance under
  // the session of the stream's request before it answers the 200 that opens it, so once it has
  // opened, a command the server checks against that session can go. A connect that replaces this
  // one, like the data layer's own reconnect as it follows the identity, is waited for in its
  // place, and so is the retry a refused or failed handshake, or a stream that died before it
  // opened, schedules. The answer is false once the connects end with no stream and none to come:
  // the page was left, or the data layer's handshake opened nothing. It's also false once
  // Config.reattachTimeoutMs passes with no answer, as with retries that keep failing or a
  // handshake or a stream that never answers: the caller stops waiting, while the connects go on
  // for the page's realtime work.
  //
  // A page that hasn't asked for the stream yet, or has been left, has none to open again.
  static reattach() {
    if (!$.isStarted || $.isSuspended) return Promise.resolve(false);

    const opened = new Promise((resolve) => {
      const answer = (isOpened) => {
        clearTimeout(deadline);
        resolve(isOpened);
      };

      const deadline = setTimeout(() => {
        $.#openWaiters = $.#openWaiters.filter((waiter) => waiter !== answer);
        resolve(false);
      }, Config.reattachTimeoutMs);

      $.#openWaiters.push(answer);
    });

    $.reconnect();

    return opened;
  }

  // Reopens the stream on a page the browser brought back from its back/forward cache, where
  // suspend() closed it. A page left before its first mount has nothing to reopen: start()
  // opens the stream once the page is mounted.
  static resume() {
    if (!$.isSuspended) return;

    $.isSuspended = false;

    if ($.isStarted) {
      $.connect();
    }

    // The new cookie may still be on its way, and this handshake alone could be refused under the
    // old one. The ask waits out a delay first, so the handshake goes before it.
    if ($.isAskingForReplica) {
      $.askForReplica();
    }
  }

  // Bump the failure counter and re-run the handshake protocol from scratch
  // after an exponential backoff delay. Shared by the handshake-failure paths
  // and the post-open EventSource onerror handler so a failure anywhere in the
  // connect lifecycle backs off identically instead of leaving realtime down.
  static scheduleReconnect() {
    // Overlapping handshakes can each ask for a retry. One timer is kept, so that suspend() and
    // reconnect() can call it off.
    clearTimeout($.reconnectTimer);

    // The user can change before the retry's handshake says who it is.
    $.#servedUser = null;

    $.reconnectAttempts++;
    const delay = $.computeReconnectDelay($.reconnectAttempts);

    $.reconnectTimer = setTimeout(() => {
      $.reconnectTimer = null;
      $.connect();
    }, delay);
  }

  // Opens the stream the first time it is called, and does nothing after that: the page asks
  // on every mount, while connect() and its retries keep the one stream alive from then on.
  // Asking again while the first handshake is still in flight or being retried would start a
  // second stream next to the first.
  static start() {
    if ($.isStarted) return;

    $.isStarted = true;

    if (!$.isSuspended) {
      $.connect();
    }
  }

  // Closes the streams when the page is left (pagehide), whether the document is being
  // destroyed or put into the back/forward cache. Chrome keeps the stream of a destroyed
  // document open (https://issues.chromium.org/issues/358538891), and over HTTP/1.1 six such
  // streams use up the connections the browser allows per origin, so every further request
  // to it stalls. Everything that could reopen the stream is cancelled along with it: the
  // timers, a handshake in flight (see runId), and an ask for an identity (see replicaAskId).
  static suspend() {
    $.isSuspended = true;
    $.replicaAskId++;
    $.runId++;

    clearTimeout($.reconnectTimer);

    $.reconnectAttempts = 0;
    $.reloadDeferrals = 0;

    $.closeStream();
    $.#closeAllRetired();
    $.#held = [];
    $.#settleOpenWaiters(false);
  }

  // Waits for the retired streams still connecting to open or fail, up to a limit, then closes those
  // that did neither. The server can have ended an older stream for one of them already, so closing it
  // at once would leave nothing delivering. And one that attached after the new stream would take its
  // place on the server. Closing it makes that unlikely but can't rule it out, since the server may be
  // handling its request already. The new stream then ends, and the client reconnects.
  static async #awaitRetiredConnects(isStale) {
    let limit;

    await Promise.race([
      Promise.all(
        $.#connectingRetired().map((source) => $.#retiring.get(source).connect),
      ),
      new Promise((resolve) => {
        limit = setTimeout(resolve, $.RETIRED_CONNECT_WAIT_MS);
      }),
    ]);

    clearTimeout(limit);

    // The run that replaced this one waits for them itself.
    if (isStale()) return;

    $.#connectingRetired().forEach($.#closeRetired);
  }

  static #closeAllRetired() {
    [...$.#retiring.keys()].forEach($.#closeRetired);
  }

  // Closed also when the browser reported an error, since it would retry the URL otherwise.
  static #closeRetired(source) {
    const retired = $.#retiring.get(source);

    if (!retired) return;

    $.#retiring.delete(source);

    clearTimeout(retired.graceTimer);
    clearTimeout(retired.maxTimer);

    source.close();
    retired.settleConnect();
  }

  static #connectingRetired() {
    return [...$.#retiring.keys()].filter(
      (source) => source.readyState === EventSource.CONNECTING,
    );
  }

  // Leaves any receipt added while the handshake was under way, which it didn't present - one
  // that replaced a presented receipt under the same key too.
  static #dropRefusedReceipts(presentedReceipts, refreshed) {
    const refreshedKeys = new Set(
      Array.from(Type.listItems(refreshed), (triple) =>
        Type.encodeMapKey(
          Type.tuple([Type.tupleGet(triple, 0), Type.tupleGet(triple, 1)]),
        ),
      ),
    );

    // The claims of page requests on their way too, so that the page mounted next doesn't bring
    // them back (see SubscriptionReceiptRegistry.claim).
    const registry = App.subscriptionReceiptRegistry;

    for (const entries of [registry.entries, ...registry.claims]) {
      for (const [key, receipt] of presentedReceipts) {
        if (!refreshedKeys.has(key) && entries.get(key) === receipt) {
          entries.delete(key);
        }
      }
    }
  }

  // Stops the clocks the stream was keeping: the heartbeat watchdog, which would otherwise end
  // whatever stream stands in its place at its deadline, and the stability timer, which would clear
  // the failure count on the strength of a stream that is gone. And the page no longer says it is
  // connected until the stream that replaces it opens.
  static #leaveStream() {
    clearTimeout($.heartbeatTimer);
    clearTimeout($.stabilityTimer);

    Hologram.dataLayer?.streamClosed();

    GlobalRegistry.set("sseConnected?", false);
  }

  // The server ends the retired streams itself once the new one has attached. This closes those it
  // didn't.
  static #limitRetired() {
    for (const [source, retired] of $.#retiring) {
      retired.graceTimer ??= setTimeout(
        () => $.#closeRetired(source),
        $.RETIRED_GRACE_MS,
      );
    }
  }

  // Marks the broadcast as scheduled for the component, and returns the mark, or null when an
  // earlier copy has run or still can on the page on screen. One scheduled on a page left before it
  // ran waits for that page's restore (see PendingActions), and never runs on another page, so its
  // copy may run there. Nor does one scheduled for a user who changed before it ran. A component that
  // wasn't mounted isn't marked, since nothing ran for it.
  //
  // A copy is still refused when the earlier one never runs because its chunk failed to load. That
  // takes a failed download in the moment both streams deliver.
  static #markBroadcast(id, cid, actorKeyChanges) {
    let ranCids = $.#ranBroadcasts.get(id);

    if (!ranCids) {
      ranCids = new Map();
      $.#ranBroadcasts.set(id, ranCids);

      // Counts broadcasts, not components, so one sent to many components can't push itself out.
      // None is forgotten while a retired stream can still deliver a second copy.
      while (
        $.#retiring.size === 0 &&
        $.#ranBroadcasts.size > $.MAX_REMEMBERED_BROADCASTS
      ) {
        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        $.#ranBroadcasts.delete($.#ranBroadcasts.keys().next().value);
      }
    }

    const cidKey = Type.encodeMapKey(cid);

    const earlierMark = ranCids.get(cidKey);

    if (
      earlierMark &&
      (earlierMark.hasRun ||
        (PendingActions.isSamePage(
          earlierMark.epoch,
          PageEpochs.componentsEpoch,
        ) &&
          PageUser.isCurrent(
            earlierMark.epoch,
            earlierMark.actorKeyChanges,
            true,
          )))
    ) {
      return null;
    }

    const mark = {
      actorKeyChanges,
      epoch: PageEpochs.componentsEpoch,
      hasRun: false,
    };

    ranCids.set(cidKey, mark);

    return mark;
  }

  // Runs a broadcast the given stream delivered. A retired stream may not have heard that the user
  // changed, and then still delivers the previous user's subscriptions. So one of theirs is held until
  // a handshake says who the user is (see #held), while one authorized by nobody runs at once. A node on an
  // earlier release sends no owner and no id, so its broadcasts can't be told apart or matched with
  // their copies, and don't run.
  static #receiveBroadcast(source, broadcast) {
    if (source === $.eventSource) {
      $.#runBroadcast(broadcast);
      return;
    }

    const {id = null, owner} = broadcast;

    if (id === null || owner === undefined) return;

    if (owner === null || owner === $.#servedUser?.actorKey) {
      $.#runBroadcast(broadcast);
    } else if ($.#servedUser === null && $.#retiring.has(source)) {
      $.#held.push({
        broadcast,
        epoch: PageEpochs.componentsEpoch,
        heldAt: Date.now(),
      });
    }
  }

  // Leaves the stream but keeps it delivering until the server ends it, which it does once the new
  // stream has attached. A stream still connecting is kept too: the server can already have ended the
  // one before for it.
  static #retireStream() {
    if ($.hasStream()) {
      const source = $.eventSource;

      let settleConnect;

      const connect = new Promise((resolve) => {
        settleConnect = resolve;
      });

      $.#retiring.set(source, {
        connect,
        graceTimer: null,
        maxTimer: setTimeout(() => $.#closeRetired(source), $.RETIRED_MAX_MS),
        settleConnect,
      });
    }

    $.#leaveStream();
  }

  // Runs the broadcast for each mounted component it names, except those it already ran for. One
  // from a node on an earlier release has no id to tell a second copy by, so it always runs.
  //
  // One authorized by nobody runs whoever is logged in by then, and one with an owner only for the
  // user it arrived for (see ActionScheduler.schedulePushed). An earlier release names no owner, so
  // its broadcasts are taken as having one.
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  static #runBroadcast({chunks, data, id = null, owner}) {
    const envelope = Deserializer.deserialize(data);
    const [actionName, params, cidsList] = Type.tupleToArray(envelope);

    const actorKeyChanges = owner === null ? null : PageUser.actorKeyChanges();

    for (const cid of Type.listItems(cidsList)) {
      if (!ComponentRegistry.isCidRegistered(cid)) continue;

      const mark =
        id === null ? null : $.#markBroadcast(id, cid, actorKeyChanges);

      if (id !== null && mark === null) continue;

      const action = Type.actionStruct({
        name: actionName,
        params: params,
        target: cid,
      });

      ActionScheduler.schedulePushed(
        action,
        chunks,
        PageEpochs.componentsEpoch,
        actorKeyChanges,
        mark && (() => (mark.hasRun = true)),
      );
    }
  }

  static #settleOpenWaiters(opened) {
    const waiters = $.#openWaiters;
    $.#openWaiters = [];

    for (const resolve of waiters) resolve(opened);
  }

  // Takes who an accepted handshake says the stream serves, and runs the broadcasts held for that
  // user. One held too long is dropped, and so is one that arrived on another page, as an action that
  // waits for its chunks is (see ActionScheduler.schedulePushed). Each runs in a microtask of its own,
  // so that one that throws neither fails the handshake nor stops the others.
  static #takeServedUser(identity) {
    $.noteIdentity(identity);
    $.#servedUser = {actorKey: identity.actorKey ?? null};

    const held = $.#held;
    $.#held = [];

    for (const {broadcast, epoch, heldAt} of held) {
      if (Date.now() - heldAt > $.HELD_BROADCAST_MAX_MS) continue;

      queueMicrotask(() => {
        if (epoch === PageEpochs.componentsEpoch) $.#runBroadcast(broadcast);
      });
    }
  }

  // The identity the receipts were issued for. Before any page or handshake has said, the
  // document's.
  static #receiptsPeriod() {
    return $.receiptsPeriod ?? IdentityTracker.documentPeriod;
  }
}

const $ = Sse;
