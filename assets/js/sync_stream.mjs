/* eslint-disable hologram/no-term-field-access -- SSE message events, not terms */
"use strict";

import Batches from "./batches.mjs";
import Deltas from "./deltas.mjs";
import {defineStructFunctions} from "./elixir/hologram/entity.mjs";
import Durability from "./durability.mjs";
import ERTS from "./erts.mjs";
import Hologram from "./hologram.mjs";
import Interpreter from "./interpreter.mjs";
import LazyQueries from "./lazy_queries.mjs";
import LocalDatabase from "./local_database.mjs";
import Logger from "./logger.mjs";
import Model from "./model.mjs";
import MountedPage from "./mounted_page.mjs";
import PageAnswers from "./page_answers.mjs";
import PageEpochs from "./page_epochs.mjs";
import PageMount from "./page_mount.mjs";
import PageRender from "./page_render.mjs";
import Replica from "./replica.mjs";
import Sse from "./sse.mjs";
import Tabs from "./tabs.mjs";
import Type from "./type.mjs";

// The sync half of the realtime stream: what the client greets the server with, the sync
// kinds the stream delivers, and what a frame does to memory - shared with the tabs that are
// handed a frame by the tab holding the stream.
export default class SyncStream {
  // The longest lists of synced types a greeting names, together, as the stream's URL spells them. The greeting
  // rides that URL, and a request line past what the server reads takes the whole stream down,
  // realtime traffic and all, while a greeting naming no types is still served by a server of the
  // same model.
  static MAX_SYNCED_TYPES_LENGTH = 4000;

  // Whether a page or a command's reply moved this tab to another user, or its stream named an
  // identity the tab can't take for the latest, and no stream has served it since. The frames of
  // the stream it had are the previous user's.
  static awaitingIdentity = false;

  // Whether this tab moved to another user and holds no replica pair for them yet, which is what a
  // write goes out under.
  static awaitingPair = false;

  // Whether the server refused a batch of this tab because its history can't place the model this
  // bundle was built against (see Batches.flush). It would refuse every other batch the same way,
  // so the tab holds its writes. Kept for the life of the page, like stopReason, but not shared
  // with the group: a tab that leads after this one asks once for itself, as a server of a rolling
  // deploy may place a model another one can't.
  static buildRefused = false;

  // The identity tag this tab last followed, so the start-over the server sends for the same change
  // isn't taken as another one.
  static followedTag = null;

  // Whether this tab's last greeting asked for sync, so the server may still be serving it a sync
  // session - which a tab that stops leading has to close (see DataLayer.followIdentity).
  static heldSync = false;

  // Whether the last handshake was made under a cookie behind the identity this tab follows, which
  // the stream would serve as the previous user (see DataLayer.takeHandshake). Writes wait for one
  // that isn't: the server would refuse them as made for another user.
  static laggingCookie = false;

  static renderScheduled = false;

  // The last rules a server handed this client in place of its bundle's, as the frame carried
  // them - kept so a tab joining the group answers by the rules the group syncs under (see
  // rulesForGroup). Null while the bundle's own are current.
  static rules = null;

  // Whether this tab's own stream has served it sync since the page loaded - so its bundle's rules
  // are the ones the server enforces, or it was handed those, or the server runs a newer model and
  // serves this bundle by its own rules (see rulesForGroup). Until then they are only what the
  // bundle was built with, which a deploy since can have left behind.
  static served = false;

  // Why the server refused a lazy query this tab shows, over the code the tab runs, or null. Kept
  // like stopReason, and apart from it, since it says nothing about the other tabs of the group.
  static refusedReason = null;

  // Why the server stopped serving this tab, or null while it is served. Kept for the life of the
  // page: what the server compared was the bundle, and a bundle cannot change without a reload.
  // Most often the reason is the server's own, taken as given rather than checked against a list,
  // since a server is always newer than the tab reading it. A refused write can tell the tab the
  // same thing, and a tab joining the group is told by the tab that heard it.
  static stopReason = null;

  // The digest of the data model the server runs, as its frames last said, or null until one did. A
  // server of a newer model serves this tab its rows in the shape this bundle reads (see
  // servedAcrossModels), but the pages it renders are the new build's.
  static servedDataModelDigest = null;

  // Whether a frame or a batch changed rows since the last render, which computed the derived
  // fields from the rows it saw (see DataLayer.rowsChangedSinceRender).
  static rowsChangedSinceRender = false;

  // The place in the log this client has been brought up to, kept across reconnects rather than
  // with the stream that delivered it: the listeners are registered again on every new stream,
  // and a place held with them would be dropped exactly when the client needs it to say what it
  // already has. What it is made of is the server's business - it is kept and handed back, and only
  // the seq at its front, the rules and the rebuild it names are read (see LocalDatabase.restore).
  static syncCursor = null;

  // Whether every row under the place held was taken under this bundle's lazy types: from this
  // tab's own stream, from a store that names them, or from a tab that declares them. Only such a
  // place is a whole pot here, since under other lazy types a type this bundle syncs whole can be
  // partial (see giveUpPlace). Set wherever a place is taken, and read only while one is held.
  //
  // A frame of this bundle's own naming a place makes it whole even over rows taken otherwise: the
  // server sends everything again to a greeting from a place taken under other lazy types (see
  // Hologram.Sync.Cursor.types_digest/4), so such a frame follows a refill.
  static placeIsWhole = false;

  // What the client tells the server so it can be kept up to date: the wire format this bundle
  // speaks, the model it was built against, the page it is on, and the rules it answers permission
  // checks by. All but the page are baked into the data model bundle the document loaded with this
  // runtime rather than read from the page, because what they answer is whether THIS JavaScript is
  // stale - a value the current server put in the page would always agree with it.
  //
  // A greeting asking for everything also marks what this client holds as awaiting the fill.
  static buildGreeting(pageModule) {
    const sync = globalThis.Hologram.sync;

    // A tab that does not lead its group says nothing about sync, so the server starts no session
    // for it and sends it no frames. ONE session per browser, however many tabs are open: the tab
    // that leads is served sync and hands what it receives to the rest.
    //
    // The connection itself stays. It carries this tab's own realtime traffic - the actions and
    // receipts the server addresses to this instance - which is per tab by design and not the
    // sync session's to consolidate.
    //
    // Nor does a tab still settling where its lead starts from (see Tabs.takingLead): a frame
    // served now would be written over a store and rows that may not stand at the place it
    // names, or are about to be cleared. It is greeted again once that is settled.
    if (pageModule === null || !Tabs.leader || Tabs.takingLead) {
      $.heldSync = false;

      return {};
    }

    $.heldSync = true;

    const pageModuleName = Interpreter.moduleExName(pageModule);

    const greeting = {
      data_model_digest: sync.dataModelDigest,
      page: pageModuleName,
      protocol_version: sync.protocolVersion,
    };

    // The rules this client holds, which are the bundle's until a server hands it others.
    greeting.policy_digest = sync.policyDigest;

    // The entity types this bundle reads rows of. A server of the same model serves its own list,
    // which a deploy changing only rules can widen past these. One running another model can't
    // know them, and serves this bundle only the ones it names, under the names this bundle knows
    // them by.
    const syncedTypes = sync.syncedTypes?.join(",");

    if (
      syncedTypes !== undefined &&
      encodeURIComponent(syncedTypes).length <= $.MAX_SYNCED_TYPES_LENGTH
    ) {
      greeting.synced_types = syncedTypes;
    }

    // Those of them this bundle syncs lazily, reading only the rows its queries ask for. A server
    // syncing one of them the other way tells it to reload, and takes a greeting naming none as
    // current. Both lists share the length a greeting carries, so the URL never grows past what
    // the server reads.
    const lazyTypes = sync.lazyTypes?.join(",");
    const syncedLength = encodeURIComponent(greeting.synced_types ?? "").length;

    if (
      lazyTypes !== undefined &&
      syncedLength + encodeURIComponent(lazyTypes).length <=
        $.MAX_SYNCED_TYPES_LENGTH
    ) {
      greeting.lazy_types = lazyTypes;
    }

    // A client arriving for the first time has no place to name, and asks for everything it may
    // see. One coming back names where it got to, and is told only what moved since.
    if ($.syncCursor !== null) {
      greeting.cursor = $.syncCursor;
    } else {
      // A greeting that asks for sync and names no place asks for EVERYTHING, so what this client
      // holds goes back to awaiting the server's word exactly as it does on a resync - there is no
      // frame in front of this one saying so, and a whole fill follows all the same.
      //
      // The case it exists for is a client cut off part way through a fill: it gave up its place
      // when that fill began and never got a new one, so it comes back here - and the rows the
      // unfinished fill had already delivered are unmarked, which would leave one revoked since
      // standing for the life of the tab.
      //
      // Only here, past the return above: a tab that does not lead and a page that has not mounted
      // greet with nothing, and marking rows for a fill that never arrives would have the leader's
      // own completeness sweep take away rows this browser rightly holds.
      //
      // The pages' answers the cut fill has caught up with go first, while the marks that say so are
      // still there (see PageAnswers.settle).
      PageAnswers.settle();
      LocalDatabase.beginRefill();

      // The stored rows go too, the way a resync takes them: a row the cut fill stored and the new
      // one no longer sends would otherwise be read back on the next page load as one the stream
      // vouched for, and a tab starting after this one would take it up the same way at once.
      Durability.clear();

      // And the group's other tabs, which hold the same rows out of the same store, are told so the
      // way a resync tells them: kept as they are, their rows would never be marked, and the new
      // fill's markers would sweep nothing there - a row gone since the cut fill would stay, and be
      // counted.
      $.tell("sync_resync", {reason: "no place to resume from"});
    }

    // The identity this browser presents - the pair it remembered from an earlier page load, or
    // the current page's when it remembers none. This client invents neither half, the same as
    // when it sends a batch. What it buys on this stream is being told how far its own writes are
    // in what a frame carries, which is what stops it applying them a second time.
    //
    // Both or neither: an id is only worth what the statement beside it vouches for, and the
    // server reads an id with no statement as no identity at all.
    if (Replica.id && Replica.token) {
      greeting.replica_id = Replica.id;
      greeting.replica_token = Replica.token;
    }

    return greeting;
  }

  // The sync kinds carry JSON rather than the JavaScript every other kind on this
  // stream is written in - a delta holds the values a database stores, and spelling those as
  // source costs ten times the bytes on the payload a whole-app fill is mostly made of.
  //
  // Each of the five the group shares hands its MEMORY work to receiveFrame and does its own
  // STORING here, which is what separates what a frame means from who received it.
  static listen(eventSource) {
    // A new stream was opened under the session as it stands now.
    $.awaitingIdentity = false;

    // Sent to every stream of a session, so each tab hears it from its own, whichever tab leads.
    eventSource.addEventListener("sync_identity", (event) => {
      const frame = JSON.parse(event.data);

      $.awaitingIdentity = false;

      // Read before the follow, which takes a tab whose store stopped out of its group and opens
      // that tab's new stream itself.
      const inGroup = Tabs.name !== null;

      const moved = Hologram.dataLayer?.followIdentity({
        actorEntityId: frame.actor_entity_id,
        actorKey: frame.actor_key,
        identityTag: frame.identity_tag,
        inverses: frame.inverses,
        syncTokensDigest: frame.sync_tokens_digest,
        userRow: frame.user_row,
      });

      // The event names no pair, and a tab in a group gets one from its move (see
      // DataLayer.followIdentity). One in no group gets it from a new stream's handshake.
      if (moved && !inGroup && Sse.isStarted) {
        Sse.reconnect();
      }

      Batches.flush();
    });

    eventSource.addEventListener("sync_deltas", (event) => {
      const frame = JSON.parse(event.data);

      if ($.dropsFrame("sync_deltas", frame)) {
        return;
      }

      $.markServedBy(frame.data_model_digest);
      const written = $.receiveFrame("sync_deltas", frame);

      // Behind memory, and only what the STREAM delivered: the rows this frame wrote, and the
      // place they are dated at, in one transaction. Rows a page carried are not written - every
      // visit carries them again - and neither are the rows a confirmed batch promoted, since
      // the server sends its own frame for that change. The rows whose inverse sets moved with a
      // pair go down beside them, but land no batch (see #recordsToStore).
      //
      // The marks the frame puts on this browser's own batches go down with them, onto the
      // queue's records (see Durability.persistFrame).
      //
      // Not awaited. What is on screen is already correct, and what this buys is only whether it
      // is still there after a reload. The other tabs are told once it has landed (see tell).
      const records = $.#recordsToStore(written);

      const stored = Durability.persistFrame(
        records,
        frame.cursor,
        LocalDatabase.takeStoredFactRemovals(),
        LocalDatabase.finalSeq(),
        {appliedSeq: frame.applied_seq, rowKeys: written},
        $.#includedOn(records),
      );

      $.tell("sync_deltas", frame, stored);
    });

    // Told to the group when another of its tabs keeps the query open, behind the rows of the frames
    // before it, which it was answered with. A refusal is told once no way of asking the query is
    // left, with the ways refused, since it says nothing to a tab that asks it in another by then.
    // One over the limit on open queries is told whoever keeps the query open, since every tab then
    // makes room (see receiveQuery).
    eventSource.addEventListener("sync_query", (event) => {
      const frame = JSON.parse(event.data);

      if ($.dropsFrame("sync_query", frame)) {
        return;
      }

      if (frame.scope === "held") {
        $.#receiveHeld(frame);

        return;
      }

      if (frame.scope === "refused") {
        frame.ways = [LazyQueries.askedAs(frame.key)];
      }

      $.receiveQuery(frame);

      const isOverLimit = frame.scope === "refused" && frame.reason === "limit";

      if (!isOverLimit && !LazyQueries.isShared(frame.key)) {
        return;
      }

      if (frame.scope === "refused" && !isOverLimit) {
        frame.ways = LazyQueries.refusedWays(frame.key);

        if (frame.ways === null) {
          return;
        }
      }

      Tabs.post({frame, kind: "query"});
    });

    eventSource.addEventListener("sync_reload", (event) => {
      const frame = JSON.parse(event.data);

      $.receiveFrame("sync_reload", frame);

      $.tell("sync_reload", frame);
    });

    eventSource.addEventListener("sync_resync", (event) => {
      const frame = JSON.parse(event.data);

      if ($.dropsFrame("sync_resync", frame)) {
        return;
      }

      $.markServed();

      $.receiveFrame("sync_resync", frame);

      // The stored rows go with the place that dated them, for the same reason the memory ones
      // do. What this browser DID - its identity, its counter, its clock - stays: a resync
      // replaces what the SERVER said, and none of those three are the server's to take away.
      //
      // Told without waiting for the clear, unlike a frame's rows: either half lost mends itself.
      // A resync heard and a clear lost leave every tab that heard it with no place, so the next to
      // lead starts over and clears again. A clear landed and a resync never heard leave the store
      // with no place, which the next to lead finds and starts over from (see Durability.repair).
      Durability.clear();

      $.tell("sync_resync", frame);
    });

    // Nothing is stored: the rules arrive on every connection that greets with older ones, and a
    // page load brings the bundle they came from.
    eventSource.addEventListener("sync_rules", (event) => {
      const frame = JSON.parse(event.data);

      $.receiveFrame("sync_rules", frame);

      $.tell("sync_rules", frame);
    });

    // A session's first frame, with the token its client asks it by.
    eventSource.addEventListener("sync_session", (event) => {
      const frame = JSON.parse(event.data);

      if (!$.dropsFrame("sync_session", frame)) {
        LazyQueries.started(frame.token);
      }
    });

    eventSource.addEventListener("synced", (event) => {
      const frame = JSON.parse(event.data);

      if ($.dropsFrame("synced", frame)) {
        return;
      }

      $.markServedBy(frame.data_model_digest);

      const written = $.receiveFrame("synced", frame);
      const records = $.#recordsToStore(written ?? []);
      const factRemovals = LocalDatabase.takeStoredFactRemovals();

      // Written down through the same call a frame's rows go down by. A marker carries no rows, but
      // the sweep can take a row out of a set a stored row holds, and that row or that pair goes
      // down again - which also takes the clock down beside it. So does a row whose inverse set
      // moved with a pair. The same truthiness the memory half tests, for the same reason: a marker
      // naming no place says nothing about where this client stands.
      const stored =
        frame.cursor || records.length > 0 || factRemovals.length > 0
          ? Durability.persistFrame(
              records,
              frame.cursor || null,
              factRemovals,
              LocalDatabase.finalSeq(),
              null,
              $.#includedOn(records),
            )
          : null;

      $.tell("synced", frame, stored);
    });
  }

  // Makes this thread, the page or a web worker, answer by the rules of a sync_rules frame. Returns the
  // inverses they added (see Model.replaceRules).
  static enforceRules(frame) {
    // Every thread applies the frame itself, so the others have the atoms it brings.
    return Type.ignoringNewAtoms(() => {
      const addedInverses = Model.replaceRules(frame.rules);

      // Rules can bring a type this bundle never carried, whose rows can arrive with them.
      defineStructFunctions();

      globalThis.Hologram.sync.policyDigest = frame.policy_digest;

      return addedInverses;
    });
  }

  // Drops the place, noting that the client held a whole pot when the place was one (see
  // placeIsWhole and LocalDatabase.noteHeldPlace). The place is what says which pages the tab has
  // caught up with, so their answers go first (see PageAnswers.settle).
  static giveUpPlace() {
    PageAnswers.settle();

    if ($.syncCursor !== null && $.placeIsWhole) {
      LocalDatabase.noteHeldPlace();
    }

    $.syncCursor = null;
    $.placeIsWhole = false;
  }

  // Whether a frame belongs to a change this tab has already made, or to the user it just left. A
  // start-over naming the tag this tab followed has nothing left to do. One naming no tag comes from
  // a server that sends no word of whom it serves, so it's the last word this tab will get.
  //
  // And whether a tab that isn't leading its group, or is still settling where a lead starts from,
  // heard a sync frame on its own stream: one that moved to another user's group can still be
  // served the session its last greeting asked for, until its next one closes it (see
  // DataLayer.followIdentity). What that session sends is the leader's to store and pass on.
  static dropsFrame(event, frame) {
    if (!Tabs.leader || Tabs.takingLead) {
      return true;
    }

    if (
      event === "sync_resync" &&
      frame.reason === "identity" &&
      (frame.identity_tag === null || frame.identity_tag === undefined)
    ) {
      // A tab still waiting for a pair goes on waiting: with none, a send could only be refused.
      $.awaitingIdentity = false;

      return false;
    }

    if ($.isFollowedStartOver(event, frame)) {
      return true;
    }

    return $.awaitingIdentity;
  }

  // Whether a frame is the server's start-over for the change this tab has already followed.
  static isFollowedStartOver(event, frame) {
    return (
      event === "sync_resync" &&
      frame.reason === "identity" &&
      frame.identity_tag !== null &&
      frame.identity_tag !== undefined &&
      frame.identity_tag === $.followedTag
    );
  }

  // Records that this tab's stream has served it, and the first time, tells the group again what
  // it knows: a tab that joined before then was handed no rules, since this bundle's own were not
  // yet known to be the ones the server enforces (see rulesForGroup), and a tab built with others
  // takes them from this. Only a tab leading a group has a stream that serves it, and a tab in no
  // group has nobody to tell.
  static markServed() {
    if ($.served) {
      return;
    }

    $.served = true;

    if (Tabs.name !== null) {
      Tabs.postState();
    }
  }

  // What a frame does to MEMORY - shared by the stream that delivered it and by a tab that was
  // handed it by another tab, since a frame means the same thing wherever it arrives from.
  // Answers the rows a deltas frame wrote, or a types marker's sweep changed, and nothing else.
  //
  // What is deliberately NOT here is the storing. Which caller writes the frame down is a question
  // about ROLES rather than about frames: one tab of a browser holds the stream and stores what it
  // delivered, and the rest apply the same frame to their own memory and store nothing.
  //
  // `ownLazyTypes` is false for a frame a tab relayed that declares other lazy types than this
  // bundle, or names none: its rows can be partial here, so the place held stops being a whole pot
  // before the frame is applied, and one the frame names isn't one either (see placeIsWhole). Only
  // the frames that bring rows or a place do that: a start-over, the rules or a reload leave the
  // place held as whole as the frames before them left it. The pages' answers the whole place has
  // caught up with go first, since a place that isn't one doesn't end them (see PageAnswers.settle).
  static receiveFrame(event, frame, ownLazyTypes = true) {
    if (!ownLazyTypes && (event === "sync_deltas" || event === "synced")) {
      if ($.placeIsWhole) {
        PageAnswers.settle();
      }

      $.placeIsWhole = false;
    }

    switch (event) {
      case "sync_deltas": {
        // Before the rows are filed, so none of them is judged by a point taken under another
        // digest of the sync tokens. Whatever was said under another digest is forgotten here, for
        // whichever reason the server started over. A frame naming no digest has none adopted.
        LocalDatabase.adoptSyncTokensDigest(frame.sync_tokens_digest);

        $.noteServedModel(frame.data_model_digest);

        const written = Deltas.apply(frame.deltas, {
          inverses: frame.inverses,
          logSeq: frame.log_seq,
        });

        // The whole row is here, and the group is handed the frame, so no tab has to be told of it.
        for (const [type, rows] of Object.entries(
          frame.deltas.put_entity ?? {},
        )) {
          for (const {id} of rows) {
            LazyQueries.verified(type, id);
          }
        }

        // How far the numbers are final once this frame's rows are in, which only its batch's last
        // frame says: its numbers are split against the point the frames before it reached, so a
        // number the frame itself makes final waits for it here, a moment.
        LocalDatabase.raiseFinal(frame.final_seq);

        // What this client's own pending writes are worth against what just arrived: every batch
        // up to the number the frame names has been applied, so its writes on these rows are in
        // the base now and the fold has to stop putting them on top.
        //
        // In the same turn as the ingest, which is what matters - the repaint below is SCHEDULED
        // rather than run, so the fold that draws the screen happens a frame later and sees the
        // base and the marks together whichever order these two lines are in.
        Batches.land(frame.applied_seq, written);

        // Mid-fill the server hands over no place, because a client holding part of a pot could
        // not honour the claim one makes. Keeping the last place it DID name is what lets a
        // client cut off mid-fill come back asking for everything again rather than for the
        // little that changed since.
        if (frame.cursor !== null) {
          $.syncCursor = frame.cursor;
          $.placeIsWhole = ownLazyTypes;
        }

        $.scheduleRender();

        return written;
      }

      // A notice rather than an order. Restarting the page would throw away what the person was
      // doing, so the person is asked instead: the render this schedules shows them a notice with a
      // way to reload, and their next navigation loads the page afresh. Until then the tab keeps
      // what it holds and goes on reading it - no session was started for it, so nothing more
      // arrives, and no completeness marker either.
      //
      // Stopped once, rendered once: a second notice is about the same bundle. Except that the
      // model outranks any other reason. The server checks the protocol first, so a deploy
      // changing both stops the tab over the protocol - and a write refused over the model then
      // says that it changed too. The stop itself holds no writes (see holdsWrites).
      case "sync_reload":
        Logger.debug(`Hologram: bundle behind the server (${frame.reason})`);

        if ($.stopReason === null) {
          $.stopReason = frame.reason;

          $.scheduleRender();
        } else if (frame.reason === "data_model_digest") {
          $.stopReason = frame.reason;
        }

        return null;

      // What follows is the whole of what this client may see rather than what changed in it, so
      // every row it holds goes back to awaiting the server's word - and stays on the screen, and
      // stays readable and writable, until the marker ending the refill says which of them the
      // server no longer sends. The place goes now either way, because it described the rows the
      // refill replaces. Given up, it says the client held a whole pot when it was one (see
      // giveUpPlace).
      //
      // Somebody else signing in is the exception, and the only one: those rows were another
      // person's and this person may not see them, so they go before anything can read them. Told
      // apart by the reason the server itself spells for it.
      //
      // Nothing is repainted here on purpose: the refill's own frames schedule that, and the
      // marker ending the refill schedules one even when the refill is empty - which is what
      // takes rows the client may no longer see off the screen in the case that produced them.
      case "sync_resync":
        Logger.debug(`Hologram: sync starting over (${frame.reason})`);

        if (frame.reason === "identity") {
          LocalDatabase.reset();

          // The derived fields the last render computed read the rows just dropped, so an action
          // run before the refill's first render computes its target's again (see
          // DataLayer.rowsChangedSinceRender).
          $.rowsChangedSinceRender = true;
        } else {
          $.giveUpPlace();
          LocalDatabase.beginRefill();

          // A refill keeps how far the numbers are final, since the rows below the point stay held
          // until its markers say which go - unless the digest of the sync tokens they were taken
          // under is no longer the server's, or the place naming it can't be read: under another
          // digest the server may give the same numbers to other saves. A refill of any other
          // reason that turns out to come under another digest says so with its first frame (see
          // LocalDatabase.adoptSyncTokensDigest). A rebuild forgets the point too, since the point
          // or a number below it can be among what went wrong, and a held number or point would be
          // kept over the one the refill sends.
          if (
            frame.reason === "retention" ||
            frame.reason === "cursor" ||
            frame.reason === "rebuild"
          ) {
            LocalDatabase.forgetFinal();
          }

          // Rules changed only where the browser can't see keep their verdict keys, so a held
          // row's verdicts would go on granting what the server may now refuse. So can a rebuild's,
          // which repairs what the server sent, and those of a place that can't be read, since the
          // server can't tell whether either happened since.
          if (
            frame.reason === "policy_digest" ||
            frame.reason === "cursor" ||
            frame.reason === "rebuild"
          ) {
            LocalDatabase.forgetVerdicts();
          }

          // The session can have been shown these rows under the numbers they had.
          LazyQueries.presentAll();
        }

        $.syncCursor = null;

        return null;

      // The rules the server enforces, handed over because this bundle was built with others, on a
      // deploy that changed only policies: taken in place, so permission checks answer by them from
      // the next render, without throwing away what the person was doing. The digest they go by is
      // what this client greets with from then on.
      case "sync_rules": {
        $.rules = frame;

        const addedInverses = $.enforceRules(frame);

        // Only the page's rows have sets to file under the inverses, as a web worker holds no rows.
        ERTS.workerPool?.shareRules(frame);
        LocalDatabase.workOutAddedInverses(addedInverses);

        $.scheduleRender();

        return null;
      }

      // The place a client that was filled and then left alone would otherwise never get. A
      // deltas frame carries none until the pot is whole, and once it is whole a quiet app
      // produces no further frame at all - so without this the client would hold everything it
      // was sent and still have nowhere to come back from, and would be filled from nothing on
      // its next visit.
      //
      // Truthy rather than a null test, unlike the deltas kind: a server built before this frame
      // carried a place sends no such key at all, and a rolling deploy can put a new bundle in
      // front of an old node.
      case "synced": {
        // Before the point the marker names is taken, as for a deltas frame.
        LocalDatabase.adoptSyncTokensDigest(frame.sync_tokens_digest);

        $.noteServedModel(frame.data_model_digest);

        // What a frame relayed to this tab left, which only the tab storing that frame takes. Kept,
        // it could take out a pair told again since (see LocalDatabase.discardUnstored).
        LocalDatabase.discardUnstored();

        // Ahead of the sweep, which goes by the rows rather than their numbers. A fill's marker
        // carries its edge, which a type's rows reach once its marker arrives, and only that
        // type's: the rows of a type still to come arrive in no number order, so one at or below
        // the edge can still follow a higher one. The marker ending the fill makes it every
        // type's.
        if (frame.scope === "types") {
          LocalDatabase.raiseTypeFinal(frame.types, frame.final_seq);
        } else {
          LocalDatabase.raiseFinal(frame.final_seq);
        }

        if (frame.cursor) {
          $.syncCursor = frame.cursor;
          $.placeIsWhole = ownLazyTypes;
        }

        let written = null;

        // A scope this client does not know names nothing it holds - a node of an older build
        // speaks of the page it connected on, which is not a claim about any type.
        if (frame.scope === "types") {
          written = LocalDatabase.markTypesSynced(
            frame.types,
            frame.applied_seq,
          );

          // Here rather than in the stream's listener, so every tab of the group rules them out of
          // its own copy of the queue.
          Batches.landUnsent(frame.types, frame.applied_seq);
        } else if (frame.scope === "all") {
          LocalDatabase.markAllSynced();

          // A lazy row an answer filed during the fill is presented with the render below.
          LazyQueries.presentCarried();
        }

        // What a query answers can change the moment a type is complete - a count that was
        // reading the server's number starts counting rows - so the marker is a reason to
        // render like any frame is.
        $.scheduleRender();

        return written;
      }
    }
  }

  // Whether the person has to reload the page for this tab to be served in full again.
  static isStopped() {
    return $.stopReason !== null || $.refusedReason !== null;
  }

  // The rows the session found this client may read, as the tab leading the group tells of them: the
  // ids, the links at them, and the rows a tab that follows can hold only as a page carried them,
  // or not at all. `landed` are that tab's marks on those rows (see Batches.landedOn), and `inverses`
  // is what the inverse sets among the links reverse on the server.
  static receiveGroupHeld(idsByType, links, records, landed, inverses) {
    $.#relink(idsByType, links, inverses);

    LazyQueries.takeHeldRecords(records, landed);

    // The records are of the rows another tab lacks alone, and this one holds the others.
    LocalDatabase.workOutConfirmedInverses(idsByType);

    // This tab stores nothing (see LocalDatabase.discardUnstored).
    LocalDatabase.discardUnstored();

    $.scheduleRender();
  }

  // What the session answers of the queries it was asked for (see LazyQueries), as this tab's own
  // stream or its group tells it. An answer to a query closed since is let go. A refusal over the
  // limit on open queries has each tab close the ones it no longer shows, whichever query it is of,
  // so that they never keep one on screen from being answered.
  static receiveQuery(frame) {
    if (frame.scope === "refused" && frame.reason === "limit") {
      LazyQueries.closeRecent();
    }

    if (!LazyQueries.isOpen(frame.key)) {
      return;
    }

    switch (frame.scope) {
      case "count":
        LazyQueries.answered(frame.key);
        LocalDatabase.putLiveCount(frame.key, frame.n);
        break;

      case "ready":
        LazyQueries.answered(frame.key);
        LocalDatabase.readyQuery(frame.key, frame.ids, frame.applied_seq);
        break;

      // A query over the limit on open ones is asked for again once another was closed. Any other
      // reason is about the code of the tab it was asked for, which only a reload replaces, so the
      // person is asked to there, as for a bundle behind the server. Not while another tab's way of
      // asking is left to try.
      case "refused":
        if (!LazyQueries.refused(frame.key, frame.reason, frame.ways)) {
          return;
        }

        LocalDatabase.staleQuery(frame.key);
        LazyQueries.closeRefused(frame.key);

        if (frame.reason !== "limit" && LazyQueries.isShown(frame.key)) {
          Logger.debug(`Hologram: lazy query refused (${frame.reason})`);

          $.refusedReason ??= frame.reason;
        }

        break;

      default:
        return;
    }

    $.scheduleRender();
  }

  // Keeps the model the server says it runs, answering whether that changed what this tab knew. A
  // frame of a build from before frames named it names none, which says nothing.
  static noteServedModel(dataModelDigest) {
    if (
      typeof dataModelDigest !== "string" ||
      dataModelDigest === $.servedDataModelDigest
    ) {
      return false;
    }

    $.servedDataModelDigest = dataModelDigest;

    return true;
  }

  // What a frame naming the server's model tells the group, ahead of the frame itself, which
  // reaches the other tabs only once it is stored: one navigating meanwhile has to know already
  // what model the server runs (see servedAcrossModels). The first frame served tells it with the
  // rest of the state (see markServed). A model the server names later - the first frame of a
  // returning tab is a resync, which names none, and a reconnect can reach a node of another
  // build - is told with the state again.
  static markServedBy(dataModelDigest) {
    const wasServed = $.served;
    const changed = $.noteServedModel(dataModelDigest);

    $.markServed();

    if (wasServed && changed && Tabs.name !== null) {
      Tabs.postState();
    }
  }

  // Whether the server serving this tab runs another model than this bundle was built against. It
  // serves the rows this bundle's pages read, but another page would come from the new build, whose
  // code reads rows of its own model - over this tab's runtime and its store, which hold this
  // bundle's. So a navigation loads the next page afresh, with the runtime and the store of the
  // new build (see DataLayer.stopped), without stopping anything until then.
  static servedAcrossModels() {
    return (
      $.servedDataModelDigest !== null &&
      $.servedDataModelDigest !== globalThis.Hologram.sync?.dataModelDigest
    );
  }

  // The rules the group's stream syncs under, as a frame carries them, for a tab joining it (see
  // Tabs.postState): the ones a server handed this tab, or, when it handed none, this bundle's own
  // - a server of the same model hands over its rules exactly when a bundle's differ from them,
  // and before anything else it serves. One running a newer model hands over none: its rules name
  // what its model calls things, and this bundle's stand for what its pages offer. A group shares
  // one model, so the rules it is handed on fit its rows. None before this tab's stream has served
  // it anything: a bundle built before a deploy would hand on rules the deploy left behind.
  static rulesForGroup() {
    if ($.rules !== null) {
      return $.rules;
    }

    if (!$.served) {
      return null;
    }

    const sync = globalThis.Hologram.sync;

    return {
      policy_digest: sync.policyDigest,
      protocol_version: sync.protocolVersion,
      rules: Model.serializedEntries(),
    };
  }

  // One render per animation frame, however many frames arrive in between: a fill lands as a
  // burst, and a repaint per frame would be work nobody sees.
  //
  // Scheduled rather than run here, always. Rendering reconciles, attaching listeners as it
  // goes, and an action dispatched by one of those renders again - a repaint started from inside
  // this handler would be a repaint started from inside a repaint.
  static scheduleRender() {
    // Set even when a render is already on its way: what it computes, it computes from the rows as
    // they stand when it runs, and until then they are newer than what the last render saw.
    $.rowsChangedSinceRender = true;

    if ($.renderScheduled) {
      return;
    }

    $.renderScheduled = true;

    window.requestAnimationFrame(() => {
      $.renderScheduled = false;

      // Frames keep arriving through a navigation, and between the destination's markup going up
      // and its mount there is a page on screen that the registry cannot yet answer for. A render
      // there would draw the page being LEFT over the destination's virtual document - the same
      // window in which an action is held rather than run. Nothing is lost by standing down: the
      // mount renders when it closes the transition.
      //
      // And before a page has mounted there is nothing to render, and while one is mounting the
      // mount's own render is on its way. A tab listens to its group from before it reads the
      // store (see DataLayer.boot), but holds every message that would ask for a render until its
      // restore, just after the mount (see Tabs.ready) - so this guards whatever else might ask
      // that early. Run first, a render would be the page's first and leave the mount's to be
      // treated as a page arriving. The mount renders what was taken up.
      if (
        MountedPage.module() === null ||
        PageMount.isMounting ||
        !PageEpochs.isSettled()
      ) {
        return;
      }

      PageRender.render();
    });
  }

  // The frame handed to the other tabs of this browser, which have no stream of their own: only
  // one tab is served sync, and what it receives is every tab's.
  //
  // AFTER the frame has been written down, which is what a tab joining the group relies on: `after`
  // is the write, and the frame goes out once it has landed (see Tabs.post). A starting tab reads
  // the store only after it has joined the group (see DataLayer.boot), so a frame posted before it
  // was listening is in the store it reads, and one posted after reaches it as this message. A
  // frame the store lost, because this tab closed before the write landed, was posted to nobody.
  //
  // A frame written down names its write (see Durability.writeId). It's this frame's, because the
  // frame is told in the turn it's written in.
  //
  // Every frame names the types this bundle declares lazy, and the ones it syncs, which this tab's
  // stream asks the server for. A completeness marker and a stop hold only for a tab that declares
  // the same lazy types and whose synced types the stream serves, and the rows and place of any
  // other frame are a whole pot only there (see Tabs.receive).
  static tell(event, frame, after = null) {
    const message = {
      event,
      frame,
      kind: "frame",
      lazyTypes: LocalDatabase.lazyTypes(),
      syncedTypes: globalThis.Hologram.sync?.syncedTypes,
    };

    if (after !== null) {
      message.writeId = Durability.writeId;
    }

    Tabs.post(message, after);
  }

  // The rows the session found this client may read, out of a page it was shown, as type -> ids, and
  // the links at them (see #relink). From here on the stream vouches for the rows, so they are
  // stored, each with how far the log went when the session read them.
  static #receiveHeld({ids: idsByType, inverses, links, log_seq: logSeq}) {
    // What a frame before it left (see LocalDatabase.discardUnstored).
    LocalDatabase.discardUnstored();

    // Read before the links are filed, since filing one makes its row forget its seq, and can change
    // the copy.
    const copies = new Map();
    const heldLogSeqs = new Map();

    for (const [type, ids] of Object.entries(idsByType)) {
      for (const id of ids) {
        copies.set(`${type} ${id}`, PageAnswers.copyRead(type, id));
        heldLogSeqs.set(`${type} ${id}`, LocalDatabase.logSeq(type, id));
      }
    }

    $.#relink(idsByType, links, inverses);

    LocalDatabase.workOutConfirmedInverses(idsByType);

    const told = [];
    const written = [];

    for (const [type, ids] of Object.entries(idsByType)) {
      for (const id of ids) {
        const isHeld = LocalDatabase.baseRow(type, id) !== null;

        if (
          isHeld &&
          (LocalDatabase.isCarried(type, id) || LazyQueries.isOwed(type, id))
        ) {
          told.push(`${type} ${id}`);
        }

        LocalDatabase.unmarkCarried(type, id);

        if (isHeld) {
          LocalDatabase.noteHeldLogSeq(
            type,
            id,
            logSeq,
            heldLogSeqs.get(`${type} ${id}`),
          );
          PageAnswers.noteTold(type, id, copies.get(`${type} ${id}`));
          written.push(`${type} ${id}`);
        }
      }
    }

    const records = $.#recordsToStore(written);

    // Stored with the rows, or the next load would count a move over a copy that holds it. In this
    // tab they stay page marks: a patch read before the move can still come, and it takes them away
    // (see Batch.forgetIncludedMoves).
    const included = $.#includedOn(records);

    const factRemovals = LocalDatabase.takeStoredFactRemovals();

    const stored =
      records.length > 0 || factRemovals.length > 0
        ? Durability.persistFrame(
            records,
            null,
            factRemovals,
            LocalDatabase.finalSeq(),
            null,
            included,
          )
        : null;

    // A type with none of its rows found is named too, with no ids.
    if (Object.values(idsByType).some((ids) => ids.length > 0)) {
      // The other tabs hold the rows the stream vouched for before, and not the ones a page
      // carried, or hold those as carried, and the session says nothing more of them.
      const message = {
        ids: idsByType,
        kind: "held",
        landed: Batches.landedOn(told),
        links,
        records: LocalDatabase.records(told),
      };

      // The links go out as the session told them, since a tab of another build judges them by its own
      // inverses.
      if (inverses !== undefined) {
        message.inverses = inverses;
      }

      // As a frame names its write (see tell).
      if (stored !== null) {
        message.writeId = Durability.writeId;
      }

      Tabs.post(message, stored);

      $.scheduleRender();
    }

    LazyQueries.held(idsByType);
  }

  // The page marks standing on the rows of the given records, the ones whose inverse sets moved too:
  // a page's copy the store read kept counts as the stream's, so it can go down with those (see
  // LocalDatabase.restore).
  static #includedOn(records) {
    return Batches.includedOn(records.map(({id, type}) => `${type} ${id}`));
  }

  // The records of the given rows, keyed "<type> <id>", and of the ones whose inverse sets moved
  // with a pair, which nothing told by name. Kept apart from the given ones up to here, since those
  // land the pending writes on them (see LocalDatabase.takeMovedInverseKeys).
  static #recordsToStore(rowKeys) {
    return LocalDatabase.records(
      new Set([...rowKeys, ...LocalDatabase.takeMovedInverseKeys()]),
    );
  }

  // Files the links the session told with the given rows, as type -> relationship -> id -> target
  // ids, and takes every other pair naming those rows out of the rows here: it may have been removed
  // while this client wasn't told. Both in one step, so that no render finds a standing pair missing.
  //
  // The links of an inverse that reverses something else here than the given meanings say are passed
  // over (see Model.foreignInverses): they neither keep a pair nor file one.
  static #relink(idsByType, statedLinks, inverses) {
    const foreign = Model.foreignInverses(inverses);

    const links = Object.fromEntries(
      Object.entries(statedLinks).map(([type, relationships]) => [
        type,
        Object.fromEntries(
          Object.entries(relationships).filter(
            ([name]) => !foreign.get(type)?.has(name),
          ),
        ),
      ]),
    );

    for (const [type, ids] of Object.entries(idsByType)) {
      LocalDatabase.deleteFactsNaming(type, new Set(ids), {
        kept: links,
        writeHolders: false,
      });
    }

    const startsInverseOf = (type, id) =>
      LocalDatabase.baseRow(type, id) !== null;

    for (const [type, relationships] of Object.entries(links)) {
      for (const [relationship, targetIdsById] of Object.entries(
        relationships,
      )) {
        for (const [id, targetIds] of Object.entries(targetIdsById)) {
          for (const targetId of targetIds) {
            LocalDatabase.addFact(type, relationship, id, targetId, {
              startsInverseOf,
            });
          }
        }
      }
    }
  }

  // Whether this tab has to hold its writes: the server would refuse them. It refused one already,
  // because it can't place this bundle's model (see buildRefused). A stop alone says nothing about
  // that, whatever its reason: the write endpoint doesn't compare protocols, and it translates a
  // batch of an older model its history places. Or the tab moved to another user and has no pair
  // for them yet. Any pair it holds after the move ends the wait: the one the store keeps for the
  // new user, the one the new user's group hands it, or a handshake's. All are the new user's, since
  // the move dropped the previous user's. Or the session's cookie still names the previous user
  // (see laggingCookie).
  static holdsWrites() {
    return (
      $.buildRefused ||
      ($.awaitingPair && Replica.id === null) ||
      $.laggingCookie
    );
  }
}

const $ = SyncStream;
