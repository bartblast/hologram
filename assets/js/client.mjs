"use strict";

import ActionScheduler from "./action_scheduler.mjs";
import App from "./app.mjs";
import AwaitedReplies from "./awaited_replies.mjs";
import BrowserLocation from "./browser_location.mjs";
import ComponentRegistry from "./component_registry.mjs";
import Config from "./config.mjs";
import Connection from "./connection.mjs";
import Deserializer from "./deserializer.mjs";
import Hologram from "./hologram.mjs";
import HologramRuntimeError from "./errors/runtime_error.mjs";
import HttpTransport from "./http_transport.mjs";
import IdentityBroadcast from "./identity_broadcast.mjs";
import IdentityTracker from "./identity_tracker.mjs";
import Interpreter from "./interpreter.mjs";
import Navigation from "./navigation.mjs";
import PageEpochs from "./page_epochs.mjs";
import PortedFunctions from "./ported_functions.mjs";
import Serializer from "./serializer.mjs";
import Sse from "./sse.mjs";
import Type from "./type.mjs";
import Utils from "./utils.mjs";

export default class Client {
  // The commands on their way, each in an object of its own, so that a command sent twice at once is
  // held until both are settled. The object also holds the command's entry on the list of replies its
  // page waits for, and whether the reply's action is on its way to the page (see sendCommand).
  //
  // A native value or a compiled pattern can come back in a reply's actions after only the command
  // held it. It still resolves, because the command is held here, and its terms with it, until the
  // copies in the reply are linked to their entries (see ERTS.copiedReference). A local variable
  // wouldn't do: an engine may free it while the request is out.
  static sentCommands = new Set();

  // How long to wait before each question in settleIdentity. They add up to about four seconds,
  // which a login's response can take to arrive after the stream has announced it.
  static IDENTITY_ASK_DELAYS_MS = [0, 100, 250, 500, 1000, 2000];

  // The number of the last request that switched the tab's subscriptions (see #nextSwitchNumber).
  // Starts at the current time, not at 0: a reloaded document can take its instance id from a
  // snapshot while the previous document's stream is still registered on the server, which would
  // refuse its switches as older ones. The snapshot brings the number it was saved with too, for
  // when the clock went back in between (see PageMount.restorePageState).
  static switchNumber = Date.now();

  // The run that binds the mounted page's subscriptions on the server, if any (see
  // bindSubscriptions): {controller, isAborted, settled}, the abort controller of its request in
  // flight, whether it was called off and the promise of the whole run, which never rejects.
  static #binding = null;

  static #identitySettling = null;

  // The recovery of a refused command under way, if any (see #recoverToken).
  static #recovery = null;

  // What #readRefusal answers once the page is reloading.
  static #RELOADING = Symbol("reloading");

  // The tag the last reply that joined a settlement under way named (see settleIdentity).
  static #namedWhileSettling = null;

  // Calls off the run of bindSubscriptions under way, if any, for a page that is being left.
  static abortBinding() {
    if ($.#binding !== null) {
      $.#binding.isAborted = true;
      $.#binding.controller?.abort();
    }
  }

  // Makes the server bind the tab's stream to the subscriptions whose receipts the tab holds, for
  // the page mounted under the given epoch. Answers the promise of the whole run, which never
  // rejects.
  //
  // Commands and the page requests of navigations wait for the run (see #postCommand and
  // fetchPage), since the server replaces the bindings when it takes the request in: a command
  // under way by then would be refused as stale, and a request of the next page could be overtaken.
  // The run of the page mounted before is called off, and waited for too.
  static bindSubscriptions(epoch) {
    const previous = $.#binding;
    $.abortBinding();

    const binding = {controller: null, isAborted: false, settled: null};
    $.#binding = binding;

    binding.settled = $.#runBinding(binding, previous, epoch).finally(() => {
      if ($.#binding === binding) {
        $.#binding = null;
      }
    });

    return binding.settled;
  }

  // The identity is the one the payload names (see DataLayer.commandIdentity).
  // Deps: [:maps.get/2]
  static buildCommandPayload(
    command,
    identity = Hologram.dataLayer?.commandIdentity(),
  ) {
    const target = Erlang_Maps["get/2"](Type.atom("target"), command);

    if (!ComponentRegistry.isCidRegistered(target)) {
      const message = `invalid command target, there is no component with CID: ${Interpreter.inspect(target)}`;
      throw new HologramRuntimeError(message);
    }

    const module = ComponentRegistry.getComponentModule(target);

    // Sent so the server can read this tab's subscriptions from signed receipts rather
    // than from its own node's registry, which holds nothing when the command lands on
    // a node that does not hold the connection.
    const subReceipts = Array.from(
      App.subscriptionReceiptRegistry.entries.values(),
    ).map((triple) => Type.tupleGet(triple, 2));

    const entries = [
      [Type.atom("instance_id"), Type.bitstring(App.instanceId)],
      [Type.atom("module"), module],
      [Type.atom("name"), Erlang_Maps["get/2"](Type.atom("name"), command)],
      [Type.atom("params"), Erlang_Maps["get/2"](Type.atom("params"), command)],
      [Type.atom("sub_receipts"), Type.list(subReceipts)],
      [Type.atom("target"), target],
      // A string key, as in buildPageRequestPayload.
      [Type.bitstring("instance_token"), Type.bitstring(App.instanceToken)],
    ];

    // Sent so the reply can name the identity the session is left with, when the tab follows another
    // one.
    if (identity) {
      entries.push(
        [Type.atom("identity_tag"), Type.bitstring(identity.identityTag)],
        [
          Type.atom("data_model_digest"),
          Type.bitstring(identity.dataModelDigest),
        ],
        [Type.atom("protocol_version"), Type.integer(identity.protocolVersion)],
      );
    }

    return Type.map(entries);
  }

  // The build values are the stream greeting's (see SyncStream.buildGreeting): a server of another
  // build turns the page down rather than hand this tab rows it would file under its own model. A
  // build without a data model sends neither, having no rows to file.
  //
  // A prefetch says that it is one, so that the server leaves the tab's subscriptions as they are.
  // Any other request carries the number of the switch it makes (see #nextSwitchNumber), and the last
  // grant the tab had heard of (see SubscriptionReceiptRegistry.lastGrant).
  //
  // The replica is named while writes of it are queued or kept on top of a page's answer, so that the
  // page says which of them its rows include (see DataLayer.queuedReplicaId).
  //
  // The digest of the ported functions the runtime defines tells the server whether to name its own
  // build's in the answer, by which the tab sees that it lacks one (see Navigation.loadNewPage).
  static buildPageRequestPayload(
    isPrefetch = false,
    switchNumber = null,
    lastGrant = null,
  ) {
    const clientClaimedSubKeys = Array.from(
      App.subscriptionReceiptRegistry.entries.values(),
    ).map((triple) =>
      Type.tuple([Type.tupleGet(triple, 0), Type.tupleGet(triple, 1)]),
    );

    const entries = [
      [Type.atom("client_claimed_sub_keys"), Type.list(clientClaimedSubKeys)],
      [Type.atom("instance_id"), Type.bitstring(App.instanceId)],
    ];

    const sync = globalThis.Hologram.sync;

    if (sync != null) {
      entries.push(
        [Type.atom("data_model_digest"), Type.bitstring(sync.dataModelDigest)],
        [Type.atom("protocol_version"), Type.integer(sync.protocolVersion)],
      );
    }

    // String keys from here on, since a server of an earlier release, which a rolling deploy can still
    // be running, raises on an atom it doesn't know. It ignores a string it doesn't know.
    entries.push([
      Type.bitstring("instance_token"),
      Type.bitstring(App.instanceToken),
    ]);

    if (PortedFunctions.digest !== null) {
      entries.push([
        Type.bitstring("ported_functions_digest"),
        Type.bitstring(PortedFunctions.digest),
      ]);
    }

    const replicaId = Hologram.dataLayer?.queuedReplicaId() ?? null;

    if (replicaId !== null) {
      entries.push([Type.bitstring("replica_id"), Type.bitstring(replicaId)]);
    }

    if (isPrefetch) {
      entries.push([Type.bitstring("prefetch?"), Type.boolean(true)]);
    }

    if (switchNumber !== null) {
      entries.push([
        Type.bitstring("switch_number"),
        Type.integer(switchNumber),
      ]);

      entries.push(...$.#lastGrantEntries(lastGrant));
    }

    return Type.map(entries);
  }

  // Checks the tab's stream against the identity a command's or a save's reply left the client
  // with, for a stream that missed the change (see DataLayer.catchUpIdentity). Every reply is
  // checked, not just one that moved the tracker: one turned away because the stream serves the
  // previous user names the tag the tracker already holds. Not for a page: a page for another user
  // follows it at mount and then opens a stream that presents the new page's receipts, and a
  // prefetched one isn't on screen. A tag another tab posted leads here too (see
  // IdentityBroadcast).
  //
  // Takes what observeIdentity answered.
  static catchUpIdentity({settling}) {
    if (settling) {
      // The server's answer can move the identity the client knows.
      settling.then(() => Hologram.dataLayer?.catchUpIdentity());
    } else {
      Hologram.dataLayer?.catchUpIdentity();
    }
  }

  static connect(sendImmediatePing) {
    Connection.connect();
    HttpTransport.restartPing(sendImmediatePing);
  }

  // Asks the server for the tag of the identity the browser's session holds now (see
  // PageUser.checkIdentity). Answers null when no answer comes - offline, say - which says nothing
  // about the identity, and so does a server that doesn't answer in time: navigations and the sync
  // stream wait on this (see settleIdentity).
  static async fetchIdentityTag() {
    const controller = new AbortController();

    const deadline = setTimeout(
      () => controller.abort(),
      Config.clientFetchTimeoutMs,
    );

    try {
      const response = await fetch("/hologram/identity-tag", {
        cache: "no-store",
        signal: controller.signal,
      });

      return response.headers.get(IdentityTracker.HEADER);
    } catch {
      return null;
    } finally {
      clearTimeout(deadline);
    }
  }

  // Finds out who is signed in, after hearing about an identity that can't be told to be the latest.
  //
  // This asks the identity route rather than repeating the request, which could run app code
  // twice. An answer older than what the client knows can be a cookie that hasn't caught up with a
  // login yet, so it's asked again after a while. Once the delays run out the answer is believed:
  // the cookie this browser holds is what the next request will be served under.
  //
  // Callers that overlap share one settlement. A reply that names a tag joins it too, but the
  // lookup under way can have been answered before the change that reply came from, so once it
  // ends, the server is asked once more unless the tab now holds that tag.
  static settleIdentity(namedTag = null) {
    if ($.#identitySettling !== null) {
      $.#namedWhileSettling = namedTag ?? $.#namedWhileSettling;

      return $.#identitySettling;
    }

    $.#identitySettling = $.#settle().finally(() => {
      $.#identitySettling = null;
    });

    return $.#identitySettling;
  }

  // Asks the server to describe a page rather than render it, for a client that renders it itself.
  //
  // The page is asked for at its own address, the one the address bar shows for it, so the server
  // picks the page the way it does for a full page load. That can be another page than the one the
  // link named. The header tells the request from a POST of the app's own.
  //
  // The URL is absolute, so that a pathname that starts with two slashes once resolved isn't read as a
  // host, and a base element doesn't change where the request goes. A path the browser resolves to
  // another origin isn't asked for, and ends in onNotPage.
  //
  // The answer is a page only when it says so: a page's middleware or init/3 can answer the request
  // instead, with any status it likes including a plain 200, so the marker header rather than the
  // status is what tells the two apart. Anything that is not a page goes to onNotPage, for the
  // caller to hand to the browser - which is also where an opaque redirect lands, redirects being
  // left to the browser rather than followed here, and where a server of another build's refusal
  // lands, the document it loads being that build's.
  //
  // The request of a navigation makes the server replace the tab's bindings, so it waits for the
  // run that binds the page on screen (see bindSubscriptions). A prefetch replaces nothing, and
  // doesn't wait. A navigation another one took over from during the wait, as isTakenOver tells,
  // isn't sent: its request would bind the tab to a page that is never shown. It ends in onNotPage,
  // where the caller lets go of what it holds for the page, as for any late answer.
  //
  // A request that goes on with the navigation of an earlier one gives the claim of that one, which
  // is let go of here (see SubscriptionReceiptRegistry.claim).
  static async fetchPage(
    onSuccess,
    onNotPage,
    {
      isPrefetch = false,
      isTakenOver = () => false,
      pagePath,
      previousClaim = null,
    },
  ) {
    let claimedSubReceipts;

    if (!isPrefetch && $.#binding !== null) {
      // Again for a run started meanwhile.
      while ($.#binding !== null) {
        await $.#binding.settled;
      }

      if (isTakenOver()) {
        App.subscriptionReceiptRegistry.releaseClaim(previousClaim);
        return onNotPage();
      }
    }

    try {
      // The receipts the request claims, which the page's adds and drops are worked out from. Taken
      // together with the payload, so that the two hold the same entries, and before anything that can
      // throw, since it lets go of the earlier claim.
      claimedSubReceipts = App.subscriptionReceiptRegistry.claim(previousClaim);

      const {origin, pathname, search} = new URL(
        pagePath,
        window.location.href,
      );

      if (origin !== window.location.origin) {
        App.subscriptionReceiptRegistry.releaseClaim(claimedSubReceipts);
        await onNotPage();

        return;
      }

      // Taken after the wait above, so a navigation that is never sent takes none. A prefetch
      // switches nothing.
      const switchNumber = isPrefetch ? null : $.#nextSwitchNumber();

      const response = await fetch(`${origin}${pathname}${search}`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "hologram-page-request": "true",
        },
        body: Serializer.serialize(
          $.buildPageRequestPayload(
            isPrefetch,
            switchNumber,
            App.subscriptionReceiptRegistry.lastGrantOf(claimedSubReceipts),
          ),
          "server",
        ),
        redirect: "manual",
      });

      // Read whatever the answer is: a page's middleware or init/3 can log the user in or out and
      // answer with something other than a page.
      const {period: identityPeriod} = $.observeIdentity(response);

      // Awaited so that whatever the callback goes on to do is part of this promise. A redirect
      // answers by fetching the next page, and without the await a failure there - the hop limit
      // being one - would reject a promise nobody holds instead of reaching the caller.
      if (response.headers.get("hologram-page-data") === "true") {
        const payload = await response.json();

        // The period the page's state was rendered in, which the page keeps once it is mounted. A
        // prefetched page can wait a while before it is shown, and the identity can change
        // meanwhile.
        payload.identityPeriod = identityPeriod;

        // The mount starts the registry from these (see PageMount.#mount).
        payload.claimedSubReceipts = claimedSubReceipts;

        // The server left the tab's subscriptions as they are, so the page's mount binds its own
        // (see PageMount.#mount). A navigation's payload can get the mark later (see
        // PagePrefetch.prefetch and PagePrefetch.handleSuccess).
        if (isPrefetch) {
          payload.isPrefetched = true;
        }

        await onSuccess(payload);
      } else {
        App.subscriptionReceiptRegistry.releaseClaim(claimedSubReceipts);
        await onNotPage();
      }
    } catch (error) {
      App.subscriptionReceiptRegistry.releaseClaim(claimedSubReceipts);

      if (error instanceof HologramRuntimeError) {
        throw error;
      }

      $.#handleFetchPageError(error);
    }
  }

  // Covered in feature tests
  static fetchPageDigest(pageModule, onSuccess, onFail) {
    const opts = {
      onSuccess,
      onError: onFail,
      onTimeout: onFail,
      timeout: Config.clientFetchTimeoutMs,
    };

    return Connection.sendRequest("page_digest", pageModule, opts);
  }

  // Covered in feature tests
  static isConnected() {
    return Connection.isConnected();
  }

  // Takes in the identity a response names, and asks the server when that can't be told to be the
  // latest word on it. Answers with the period and, when the server was asked, the promise of its
  // answer.
  static observeIdentity(response) {
    const heldTag = IdentityTracker.tag;
    const period = IdentityTracker.observeResponse(response);

    if (period !== IdentityTracker.SUPERSEDED) {
      const tag = response.headers.get(IdentityTracker.HEADER);

      IdentityBroadcast.confirm(tag, {moved: tag !== heldTag});
    }

    // Not awaited: what the reply carries doesn't wait for the server's answer.
    const settling =
      period === IdentityTracker.SUPERSEDED
        ? $.settleIdentity(response.headers.get(IdentityTracker.HEADER))
        : null;

    return {period, settling};
  }

  // The epoch stamps the next action the reply carries: it is the page the command was sent from, so
  // that the action of a reply landing after a navigation waits for that page to be restored instead
  // of running against the destination (see ActionScheduler.schedulePushed). A command the user
  // triggered passes the displayed page's epoch, a command an action put passes that action's. The
  // default reads the registry when the command is sent, never when the reply arrives. The reply's
  // self echoes are not stamped with it: see below.
  //
  // A command the CSRF check refused because the browser moved to another session of the same user,
  // which another tab loading at the same time can cause, is sent once more after the tab takes the
  // session's token and reattaches its stream under it (see #recoverToken). One whose browser moved
  // to another user reloads the page instead, once this tab's writes are saved, so a command never
  // runs as someone else than the user the page shows.
  //
  // A redirect the reply carries, which the command's middleware ended it with, is followed only
  // when no navigation began since the command was sent, so that what the visitor did last is what
  // they get.
  //
  // Until its reply is taken in, the command is on the list of what its page waits for, so that
  // another document, or this one once leaving it failed the request, doesn't restore the page
  // without what the reply brings (see AwaitedReplies). A reply's action takes over from it once its
  // chunks are in, and it stays on the list when one can't be had. It stays there also when no whole
  // answer came, since leaving the page can be what failed the request. Anything else that ends the
  // command takes it off.
  // Deps: [:maps.get/2]
  static async sendCommand(command, epoch = PageEpochs.registryEpoch) {
    // Read once, so that the reply is compared with the identity its own payload named.
    const sentIdentity = Hologram.dataLayer?.commandIdentity() ?? null;

    const navigation = Navigation.count;

    // Serialized once: a command sent again goes as it went the first time, to the module it was
    // sent to even when the user has navigated since. Sent as bytes, since a browser adds a content
    // type to a string and none to bytes. The host's Plug.Parsers leaves a body without one unread,
    // whatever it is configured with, so the server's command endpoint reads it, with a limit of its
    // own.
    const body = new TextEncoder().encode(
      Serializer.serialize(
        $.buildCommandPayload(command, sentIdentity),
        "server",
      ),
    );

    const commandName = Erlang_Maps["get/2"](Type.atom("name"), command);

    const sentCommand = {
      command,
      isActionOnItsWay: false,
      replyEntry: AwaitedReplies.add(epoch, Type.atomToString(commandName)),
    };

    $.sentCommands.add(sentCommand);

    try {
      const refusal = await $.#postCommand(
        sentCommand,
        epoch,
        sentIdentity,
        navigation,
        body,
        true,
      );

      if (refusal !== null) {
        await $.#waitForAnswer($.#recoverToken(refusal), sentCommand);

        await $.#postCommand(
          sentCommand,
          epoch,
          sentIdentity,
          navigation,
          body,
          false,
        );
      }
    } finally {
      $.sentCommands.delete(sentCommand);

      const {isActionOnItsWay, replyEntry} = sentCommand;

      if (!isActionOnItsWay && replyEntry.failedAt === undefined) {
        AwaitedReplies.remove(epoch, replyEntry);
        ActionScheduler.storeLeftPageAgain(epoch);
      }
    }
  }

  // Asks the sync session with the given token to run the given ops (see LazyQueries), which it
  // answers over the stream, unless it took one replacing it: `number` is the request's own, and
  // `replaces` the numbers of the ones it replaces. Answers the status of the reply, or null when
  // none came.
  //
  // A request the CSRF check refused because the browser moved to another session of the same user
  // moves the tab onto that session as a refused command does (see #recoverToken), and answers null,
  // so that LazyQueries asks again: the stream reattached under the session starts a sync session
  // of its own, which is asked for everything. One whose browser moved to another user reloads the
  // page once this tab's writes are saved, and answers null too.
  static async sendSyncOps(token, {number, replaces}, ops) {
    const controller = new AbortController();

    // Read when sent, so that a refusal is recovered from only while the tab still holds it.
    const sentToken = globalThis.Hologram.csrfToken;

    const headers = {
      "X-Csrf-Token": sentToken,
    };

    // The user the page on screen acts for, which a refusal by the CSRF check is answered by.
    const sentSeal = globalThis.Hologram.pageUserSeal;

    if (sentSeal) {
      headers["X-Hologram-User-Seal"] = sentSeal;
    }

    // Sent as bytes, so that the browser adds no content type and the server's sync endpoint reads
    // the body itself (see sendCommand).
    const body = new TextEncoder().encode(
      Utils.stringifyWellFormed({
        instance_id: App.instanceId,
        instance_token: App.instanceToken,
        number,
        ops,
        replaces,
        token,
      }),
    );

    const opts = {
      method: "POST",
      headers,
      body,
      signal: controller.signal,
    };

    const deadline = setTimeout(
      () => controller.abort(),
      Config.writeTimeoutMs,
    );

    let identity = null;
    let refusal = null;

    try {
      const response = await fetch("/hologram/sync", opts);

      identity = $.observeIdentity(response);

      if (response.ok) {
        return response.status;
      }

      refusal = await $.#readRefusal(
        response,
        sentToken,
        true,
        sentSeal,
        identity,
      );

      if (refusal === null) {
        return response.status;
      }
    } catch {
      return null;
    } finally {
      clearTimeout(deadline);

      if (identity !== null) {
        $.catchUpIdentity(identity);
      }
    }

    if (refusal !== $.#RELOADING) {
      await $.#recoverToken(refusal);
    }

    return null;
  }

  // Takes in the reply to a request sent from outside the client with the given CSRF token and user
  // seal, which the server refused, as the dev database notice's run is, the way a refused command's reply is
  // taken in. Answers "resend" once the tab has moved onto the session the browser holds now, the
  // CSRF check having refused the request because the browser moved to it, so that the request may
  // go once more with the tab's token, or once the page holds another seal than the request went
  // with (see #readRefusal), "reloading" when the browser moved to another user and the page
  // reloads, and "failed" for any other refusal. Only the first refusal of a request may
  // recover: mayRecover is false for the reply to one sent again, which answers "failed" unless it
  // reloads. mayReload says whether the page may reload when the browser moved to another user, for a
  // caller that could lose something to it: while it answers false, the page is left as it is and the
  // answer is "failed". It's a function, since what it says can change while the page waits to reload.
  static async takeRefusal(
    response,
    sentToken,
    mayRecover,
    sentSeal,
    mayReload = () => true,
  ) {
    let identity = null;
    let refusal = null;

    try {
      identity = $.observeIdentity(response);

      refusal = await $.#readRefusal(
        response,
        sentToken,
        mayRecover,
        sentSeal,
        identity,
        mayReload,
      );
    } finally {
      if (identity !== null) {
        $.catchUpIdentity(identity);
      }
    }

    if (refusal === $.#RELOADING) {
      return "reloading";
    }

    if (refusal === null || !mayRecover) {
      return "failed";
    }

    await $.#recoverToken(refusal);

    return "resend";
  }

  static whenConnected(timeoutMs) {
    return Connection.whenConnected(timeoutMs);
  }

  // Sends a command's request and takes in its reply. Answers the refusal to recover from when the
  // CSRF check refused it, the browser having moved to another session of the same user, and
  // mayRecover allows it, and null otherwise.
  // Deps: [:maps.get/2]
  static async #postCommand(
    sentCommand,
    epoch,
    sentIdentity,
    navigation,
    body,
    mayRecover,
  ) {
    // The user the page on screen acts for, which a refusal by the CSRF check is answered by. Read
    // before the wait below, during which another page can take the place of the command's own, and
    // on each call, so that a command sent again goes with the seal the page holds by then.
    const sentSeal = globalThis.Hologram.pageUserSeal;

    // Sent while its page's subscriptions are being bound, it could be refused as stale. Once the
    // page is left it no longer waits: sent after the next page's subscriptions are bound, it would
    // change those. Awaited right here, so that it goes out ahead of the next page's run, which
    // started waiting for the same promise later.
    if ($.#binding !== null && !PageEpochs.isLeft(epoch)) {
      const userStamp = $.#userStamp();

      do {
        await $.#binding.settled;
      } while ($.#binding !== null && !PageEpochs.isLeft(epoch));

      // The server would run it as the new user, with what the previous one typed.
      if ($.#userStamp() !== userStamp) {
        console.warn(
          "Hologram: dropped a command that was waiting to be sent when the logged-in user changed:",
          Interpreter.inspect(
            Erlang_Maps["get/2"](Type.atom("name"), sentCommand.command),
          ),
        );

        return null;
      }
    }

    // Read when sent, so that a command sent again goes with the token it was recovered with.
    const sentToken = globalThis.Hologram.csrfToken;

    const headers = {
      "X-Csrf-Token": sentToken,
    };

    if (sentSeal) {
      headers["X-Hologram-User-Seal"] = sentSeal;
    }

    // Checked once the reply is taken in, whatever came of it: the new stream's handshake presents
    // the receipts the reply added.
    let identity = null;

    try {
      const response = await $.#waitForAnswer(
        fetch("/hologram/command", {
          method: "POST",
          headers,
          body,
        }),
        sentCommand,
      );

      // Read before the status: a command turned away can still have come with another identity
      // than the one the client knew, and this reply is where the client learns of it.
      identity = $.observeIdentity(response);

      const takeReply = () =>
        $.#takeReply(
          response,
          sentCommand,
          epoch,
          sentIdentity,
          navigation,
          identity,
        );

      if (!response.ok) {
        const refusal = await $.#readRefusal(
          response,
          sentToken,
          mayRecover,
          sentSeal,
          identity,
        );

        if (refusal === $.#RELOADING) {
          return null;
        }

        if (refusal !== null && mayRecover) {
          return refusal;
        }

        // Set only when the server itself refused the command over one of its limits, which the body
        // names. The body of a proxy's 413 can be anything, an HTML page say.
        if (response.headers.get("hologram-command-too-large") === "true") {
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          $.#failCommand(await $.#waitForAnswer(response.text(), sentCommand));
        }

        // Middleware that ended the command with this status changed its subscriptions first, and
        // the body is a reply that carries their receipts. Without the header it can be anything.
        // A body that can't be read doesn't hide the status the command failed with.
        try {
          if (response.headers.get("hologram-command-reply") === "true") {
            await takeReply();
          }
        } finally {
          $.#failCommand(response.status);
        }
      }

      await takeReply();

      return null;
    } catch (error) {
      if (error instanceof HologramRuntimeError) {
        throw error;
      }

      $.#failCommand(error);
    } finally {
      if (identity !== null) {
        $.catchUpIdentity(identity);
      }
    }
  }

  // Reads what a refused command's reply says to do about it: #RELOADING once the page is reloading,
  // the browser having moved to another user, a refusal to recover from (see #recoverToken) when
  // it moved to another session of the same user, and null for any other refusal. Takes the seal
  // the request went with and what observeIdentity answered for the reply.
  //
  // The page reloads only if it still holds the seal the request was sent with when the refusal
  // comes. One mounted since, or told of its user by a reply since, holds another seal, which the
  // refusal says nothing about: it can name the same user, each seal being encrypted anew, or the
  // one the page acts for now. The request is sent once more with it then, for the server to answer
  // for the page as it is, as a refusal to recover from with no token to take (see #recoverToken).
  //
  // It reloads once this tab's writes are in the store, which the reload would otherwise cut short,
  // or after a deadline (see DataLayer.saved). The page is live through that wait and the store can
  // fail during it, so the seal is compared and mayReload asked again after it. A link clicked during
  // the wait loses to the reload unless its page is mounted by then. With mayRecover false the
  // request can't go once more, so a seal that changed during the wait doesn't stop the reload: the
  // request would fail only because of the wait. Where mayReload answers false nothing reloads, and
  // a refusal that would is one of the others.
  //
  // A refusal to recover from names the identity the browser's session holds now, the server
  // having made the token for the session the request's cookie carried. Its tag is taken in even
  // when it reads as no newer than the tab's, which the session the browser kept gives when it
  // started before the tab's own, rather than waiting for the server to be asked: until the tracker
  // holds that tag, the stream's handshake and the reply of the command sent again are turned away
  // as made for another identity. The answer of the settlement already under way names the same
  // tag. The identity observeIdentity answered is updated to match, so that the stream catches up
  // with it at once (see catchUpIdentity).
  static async #readRefusal(
    response,
    sentToken,
    mayRecover,
    sentSeal,
    identity,
    mayReload = () => true,
  ) {
    if (response.status !== 403) {
      return null;
    }

    if (response.headers.get("hologram-user-changed") === "true") {
      const holdsSentSeal = () => globalThis.Hologram.pageUserSeal === sentSeal;

      if (!holdsSentSeal()) {
        return {sentToken, token: null};
      }

      if (mayReload()) {
        await Hologram.dataLayer?.saved();
      }

      if (mayRecover && !holdsSentSeal()) {
        return {sentToken, token: null};
      }

      if (!mayReload()) {
        return null;
      }

      BrowserLocation.reload();

      return $.#RELOADING;
    }

    const token = response.headers.get("hologram-csrf-token");

    if (token === null) {
      return null;
    }

    if (identity.period === IdentityTracker.SUPERSEDED) {
      identity.period = IdentityTracker.takeResponse(response);
      identity.settling = null;

      IdentityBroadcast.confirm(response.headers.get(IdentityTracker.HEADER), {
        moved: true,
      });
    }

    return {sentToken, token};
  }

  // Moves the tab onto the session the browser holds now, for a request the CSRF check refused
  // because the browser moved to it (see sendCommand, sendSyncOps and takeRefusal): reattaches the
  // stream, which the server attaches the tab's instance under, then takes the session's token, so
  // that the command sent again passes the instance check too. The token is taken last: a command
  // sent with it before the instance is attached would pass the CSRF check and fail the instance
  // check, which isn't recovered from, while one sent with the old token is refused by the CSRF
  // check and waits here.
  // Refusals that overlap share one recovery: one that finds the token changed since its command
  // was sent, another recovery having taken it, goes straight to sending again. One with no token
  // has nothing to move onto, and goes straight to sending again too (see #readRefusal).
  static async #recoverToken({sentToken, token}) {
    if (token === null) {
      return;
    }

    while ($.#recovery !== null) {
      await $.#recovery;
    }

    if (globalThis.Hologram.csrfToken !== sentToken) {
      return;
    }

    $.#recovery = (async () => {
      await Sse.reattach();

      globalThis.Hologram.csrfToken = token;
    })().finally(() => {
      $.#recovery = null;
    });

    await $.#recovery;
  }

  // The payload entries of the last grant the tab had heard of. Before its first stream opens they
  // name no stream, which tells the server that the tab has heard of none. String keys, as for the
  // switch number in buildPageRequestPayload.
  static #lastGrantEntries(lastGrant) {
    return [
      [Type.bitstring("last_grant_id"), Type.integer(lastGrant?.id ?? 0)],
      [
        Type.bitstring("stream_handshake_id"),
        Type.bitstring(lastGrant?.handshakeId ?? ""),
      ],
    ];
  }

  // Numbers a request that switches the tab's subscriptions. The server can handle such requests out
  // of order, and refuses a switch with a lower number than the last one it applied. Always higher
  // than the number before, also when the clock stands still or goes back.
  static #nextSwitchNumber() {
    $.switchNumber = Math.max($.switchNumber + 1, Date.now());

    return $.switchNumber;
  }

  // Posts the receipts the tab holds now for the server to bind, and answers whether it took them.
  static async #postBinding(binding) {
    const controller = new AbortController();
    binding.controller = controller;

    const deadline = setTimeout(
      () => controller.abort(),
      Config.clientFetchTimeoutMs,
    );

    try {
      const receipts = Array.from(
        App.subscriptionReceiptRegistry.entries.values(),
      ).map((triple) => Type.tupleGet(triple, 2));

      const payload = Type.map([
        [Type.atom("instance_id"), Type.bitstring(App.instanceId)],
        [Type.atom("receipts"), Type.list(receipts)],
        // String keys, as in buildPageRequestPayload.
        [Type.bitstring("instance_token"), Type.bitstring(App.instanceToken)],
        [Type.bitstring("switch_number"), Type.integer($.#nextSwitchNumber())],
        ...$.#lastGrantEntries(App.subscriptionReceiptRegistry.lastGrant()),
      ]);

      const response = await fetch("/hologram/subscriptions", {
        method: "POST",
        headers: {"Content-Type": "application/json"},
        body: Serializer.serialize(payload, "server"),
        signal: controller.signal,
      });

      return response.ok;
    } catch {
      return false;
    } finally {
      clearTimeout(deadline);
    }
  }

  // Binds the page's subscriptions (see bindSubscriptions). A failed request is sent once more. So
  // is one the server took while the identity changed: it may have gone with the previous cookie,
  // and bound the previous user's receipts after the stream dropped them. When that doesn't settle
  // it, the stream is opened again, whose handshake presents the receipts and keeps retrying.
  static async #runBinding(binding, previous, epoch) {
    if (previous !== null) {
      await previous.settled;
    }

    const isOver = () => binding.isAborted || PageEpochs.isLeft(epoch);

    let hasFailed = false;
    let isResent = false;

    while (!isOver()) {
      const period = IdentityTracker.period;
      const isTaken = await $.#postBinding(binding);

      if (isOver() || (isTaken && IdentityTracker.isCurrent(period))) {
        return;
      }

      if (isTaken ? isResent : hasFailed) {
        // Closed first, so that the handshake binds the receipts it presents rather than keep the
        // subscriptions of the old stream. Not awaited: what waits for the run doesn't wait for the
        // stream.
        Sse.reconnect({closeFirst: true});
        return;
      }

      if (isTaken) {
        isResent = true;
      } else {
        hasFailed = true;
      }
    }
  }

  static async #settle() {
    await $.#askForIdentity();

    while ($.#namedWhileSettling !== null) {
      const named = $.#namedWhileSettling;

      $.#namedWhileSettling = null;

      if (IdentityTracker.tag !== named) {
        await $.#askForIdentity();
      }
    }
  }

  static async #askForIdentity() {
    let answer = null;

    for (const delayMs of $.IDENTITY_ASK_DELAYS_MS) {
      if (delayMs > 0) {
        await new Promise((resolve) => setTimeout(resolve, delayMs));
      }

      answer = await $.fetchIdentityTag();

      if (answer !== null && !IdentityTracker.isOlder(answer)) {
        break;
      }
    }

    if (answer !== null) {
      IdentityTracker.observe(answer);
    }
  }

  // Takes in what a command's reply carries: its receipts, its user, the actions it pushes and the
  // redirect the command's middleware ended it with. Takes what observeIdentity answered for the
  // response.
  // Deps: [:maps.get/2]
  static async #takeReply(
    response,
    sentCommand,
    epoch,
    sentIdentity,
    navigation,
    identity,
  ) {
    const {command, replyEntry} = sentCommand;

    // The chunks are the ones the struct types in the next action and in the self echoes need
    // (see ActionScheduler.schedulePushed). A reply from a server that names none has none.
    const {
      action,
      chunks = [],
      identity: replyIdentity,
      redirect = null,
      selfEchoChannels: serializedSelfEchoChannels,
      selfEchoes: serializedSelfEchoes,
      status,
      subReceiptAdds: serializedSubReceiptAdds,
      subReceiptDrops: serializedSubReceiptDrops,
      subReceiptDropsRefused = false,
    } = await $.#waitForAnswer(response.json(), sentCommand);

    if (status === 0) {
      $.#failCommand(action);
    }

    const nextAction = Deserializer.deserialize(action);
    const selfEchoes = Deserializer.deserialize(serializedSelfEchoes);

    // A reply that names no identity was made for the one the command was sent under. Null when
    // the command named none, and then there is nothing to compare.
    const replyTag =
      replyIdentity?.identityTag ?? sentIdentity?.identityTag ?? null;

    // Another identity than the latest one the tab knows, say because it changed while the reply
    // was on its way. What the reply pushes was made for a user the tab doesn't follow, and would
    // write as the one it holds. A redirect is dropped with it.
    if (replyTag !== null && replyTag !== IdentityTracker.tag) {
      if (
        !Type.isNil(nextAction) ||
        !Type.isEmptyList(selfEchoes) ||
        redirect
      ) {
        $.#warnOfDroppedActions(command);
      }

      return;
    }

    // Past the identity check, so that a reply made for another identity changes no receipts
    // either. A reply whose page has been left changes none, also when the page has been restored
    // since: the registry answers for the page mounted since, whose subscriptions the left page's
    // command knew nothing of.
    if (!PageEpochs.isLeft(epoch)) {
      App.subscriptionReceiptRegistry.mergeReply(
        Deserializer.deserialize(serializedSubReceiptAdds),
        Deserializer.deserialize(serializedSubReceiptDrops),
        subReceiptDropsRefused,
      );
    }

    // The command ran as the user the reply's seal names, which a command that signs a user in
    // makes another one than the page's period was rendered for. The page on screen acts for that
    // user from now on. Taken only here, past the identity check: a reply made for another
    // identity is dropped, and the page goes on acting for the user it acted for. So is the seal
    // of a reply whose period isn't the one lasting now, which the check above doesn't see when
    // the command named no identity: the tab had moved past its identity when it arrived, or
    // moved on while its body was on its way. Nor is the seal of a reply whose page has been left:
    // the page mounted since was answered for a user of its own, which a login kept in a session
    // entry of the app's can change without the period moving on.
    const userSeal = response.headers.get(IdentityTracker.SEAL_HEADER);

    if (
      userSeal !== null &&
      identity.period === IdentityTracker.period &&
      !PageEpochs.isLeft(epoch)
    ) {
      globalThis.Hologram.pageUserSeal = userSeal;
    }

    if (replyIdentity) {
      // So that the tab holds the new user when what the reply pushes is scheduled.
      Hologram.dataLayer?.followReplyIdentity(replyIdentity);
    }

    if (!Type.isNil(nextAction)) {
      ActionScheduler.schedulePushed(
        nextAction,
        chunks,
        epoch,
        undefined,
        null,
        () => AwaitedReplies.remove(epoch, replyEntry),
      );

      sentCommand.isActionOnItsWay = true;
    }

    // A self echo is the sender's own copy of a broadcast, so it goes where a broadcast from
    // another tab goes: to the page on screen when it arrives, since the subscription it answers
    // may have survived a navigation (a layout's, say), and nowhere when its target is not on
    // that page, the way SSE skips a pushed action for a cid the page does not hold. The server
    // picked the targets from the subscriptions the command was sent with, so one of them can
    // be a component only the page since left had, or one the page mounted since holds without
    // the subscription. So once the page the command was sent from has been left, an echo also
    // needs the receipt for its {channel, target}. While that page is still the one mounted, the
    // targets are its own subscriptions, and the receipt check is skipped: a receipt another
    // command's reply carries may still be on its way. A reply from a server of an earlier release
    // names no channels, and its echoes get the target check alone.
    const selfEchoChannels =
      serializedSelfEchoChannels === undefined || !PageEpochs.isLeft(epoch)
        ? null
        : Type.listToArray(
            Deserializer.deserialize(serializedSelfEchoChannels),
          );

    Type.listToArray(selfEchoes).forEach((action, index) => {
      const target = Erlang_Maps["get/2"](Type.atom("target"), action);

      if (
        ComponentRegistry.isCidRegistered(target) &&
        (selfEchoChannels === null ||
          App.subscriptionReceiptRegistry.has(selfEchoChannels[index], target))
      ) {
        ActionScheduler.schedulePushed(action, chunks);
      }
    });

    if (redirect) {
      // The check above doesn't see a stale reply when the command named no identity.
      if ($.#isReplyStale(response, identity)) {
        $.#warnOfDroppedActions(command);
        return;
      }

      // Not awaited: a page that fails to load reports itself, and checking the stream's identity
      // doesn't wait for a page.
      Navigation.followCommandRedirect(redirect, epoch, navigation);
    }
  }

  // Whether the tab is known to have moved past the identity a reply was made for, before the reply
  // arrived or while its body was on its way. A superseded reply that isn't older doesn't count: one
  // for a cleared session is superseded too, and its redirect to a login page has to be followed.
  static #isReplyStale(response, identity) {
    return identity.period === IdentityTracker.SUPERSEDED
      ? IdentityTracker.isOlder(response.headers.get(IdentityTracker.HEADER))
      : identity.period !== IdentityTracker.period;
  }

  // Waits for a part of what answers a command: the response, its body or the token to send it again
  // with. When the part never comes, that is noted at once, before the page can be saved again: a
  // browser fails the requests of a page being left before its last save (see AwaitedReplies). A
  // body that isn't the JSON it should be did come whole.
  static async #waitForAnswer(promise, sentCommand) {
    try {
      return await promise;
    } catch (error) {
      if (!(error instanceof SyntaxError)) {
        AwaitedReplies.markFailed(sentCommand.replyEntry);
      }

      throw error;
    }
  }

  static #warnOfDroppedActions(command) {
    console.warn(
      "Hologram: dropped the actions of a command's reply that was made for another identity than the latest one:",
      Interpreter.inspect(Erlang_Maps["get/2"](Type.atom("name"), command)),
    );
  }

  static #failCommand(message) {
    throw new HologramRuntimeError(`command failed: ${message}`);
  }

  static #handleFetchPageError(message) {
    throw new HologramRuntimeError(`page fetch failed: ${message}`);
  }

  // Compared with an earlier one, tells whether the logged-in user changed since. An app with no
  // data layer has no count of the changes, and there the identity period stands in for it, which
  // ends with every login and logout, but also when the same user moves to another session.
  static #userStamp() {
    return Hologram.dataLayer?.actorKeyChanges() ?? IdentityTracker.period;
  }
}

const $ = Client;
